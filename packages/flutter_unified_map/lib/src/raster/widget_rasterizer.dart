import 'dart:async';
import 'dart:developer' show Timeline;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// The PNG bytes of a rasterised widget, and whether it had stopped changing when it was captured.
///
/// [settled] false means the widget was still painting something different from one capture to the next, or still
/// painting nothing at all, when [WidgetRasterizer.maxSettleTime] ran out: the bytes are what it showed at the
/// deadline, and the caller may rasterise it again later.
@immutable
class RasterizedWidget {
  final Uint8List bytes;
  final bool settled;

  const RasterizedWidget({required this.bytes, required this.settled});
}

/// Renders a widget off-screen to PNG bytes at a device pixel ratio.
///
/// The widget is mounted under a private [BuildOwner] / [PipelineOwner] tree, so nothing appears on screen.
/// Most icons are finished at once: a first capture that paints something, with no rebuild scheduled once the
/// pending callbacks have run, nothing left to fill in (see below) and no [DecorationImage], is returned as it is. Otherwise the widget is
/// captured every [settleDelay] until two consecutive captures paint exactly the same thing and nothing is pending,
/// for at most `settleTime` ([maxSettleTime] by default). Comparing captures is what catches a widget that keeps
/// rebuilding; a capture that paints nothing at all never counts as settled, since the widget is then still waiting
/// for something.
///
/// Stability alone is not enough for a widget that paints part of itself first and fills the rest later — a
/// cluster badge showing its count before the picture behind it is neither blank nor finished, and it holds still
/// in between. So a tree that still holds an image being decoded, or a box taking up room with nothing in it (what
/// `SvgPicture` and the other asynchronous painters leave where their picture will go), is never settled either.
/// A box left empty on purpose cannot be told from one about to be filled, so an icon holding a spacer is only
/// returned at the deadline: size its neighbours or use padding instead.
///
/// What it shows at the deadline is returned with [RasterizedWidget.settled] false: for deterministic icons, pass a
/// pre-rendered image (`Image.memory`) and a stable icon key.
///
/// Only [maxConcurrentRenders] widgets are rendered at a time, so each one gets its settle budget in wall-clock
/// time instead of spending it waiting behind the others. The ambient data of `context` is read before queueing,
/// while the caller's element is still the one that asked. A [RenderRequest] orders the queue by priority (then
/// first come, first served) and drops a queued render no longer wanted.
abstract class WidgetRasterizer {
  static const maxConcurrentRenders = 4;

  /// Renders wanted [IconPriority.ahead] of time use at most this many slots, so one is always free for an icon the
  /// map waits for; queued, they come after every other render.
  static const maxConcurrentAhead = 3;
  static const settleDelay = Duration(milliseconds: 16);
  static const maxSettleTime = Duration(milliseconds: 2000);

  static Future<RasterizedWidget> render(
    Widget widget, {
    required Size logicalSize,
    required double pixelRatio,
    BuildContext? context,
    Duration settleTime = maxSettleTime,
    RenderRequest? request,
  }) async {
    // Read without depending on them: the map tracks the appearance itself and clears its icons when it changes.
    final view =
        (context != null ? View.maybeOf(context) : null) ??
        WidgetsBinding.instance.platformDispatcher.implicitView ??
        WidgetsBinding.instance.platformDispatcher.views.first;
    final mediaQuery = context?.getInheritedWidgetOfExactType<MediaQuery>()?.data ?? MediaQueryData.fromView(view);
    final themes = context != null ? InheritedTheme.capture(from: context, to: null) : null;
    final textDirection = context?.getInheritedWidgetOfExactType<Directionality>()?.textDirection ?? TextDirection.ltr;

    Widget tree = SizedBox.fromSize(size: logicalSize, child: widget);
    if (themes != null) tree = themes.wrap(tree);
    tree = MediaQuery(
      data: mediaQuery.copyWith(size: logicalSize, devicePixelRatio: pixelRatio, padding: EdgeInsets.zero),
      child: Directionality(textDirection: textDirection, child: tree),
    );

    final queuedAt = Timeline.now;
    final waiter = _Waiter(request, _queued++);
    _queue.add(waiter);
    _startNext();
    if (!await waiter.started.future) throw const RasterizationCancelled();
    final startedAt = Timeline.now;
    var captures = 0;
    var uiMicros = 0;
    final boundary = RenderRepaintBoundary();
    final renderView = RenderView(
      view: view,
      configuration: ViewConfiguration(
        logicalConstraints: BoxConstraints.tight(logicalSize),
        physicalConstraints: BoxConstraints.tight(logicalSize * pixelRatio),
        devicePixelRatio: pixelRatio,
      ),
      child: RenderPositionedBox(alignment: Alignment.center, child: boundary),
    );
    final pipelineOwner = PipelineOwner();
    final focusManager = FocusManager();
    var rebuildScheduled = false;
    final buildOwner = BuildOwner(focusManager: focusManager, onBuildScheduled: () => rebuildScheduled = true);
    pipelineOwner.rootNode = renderView;
    renderView.prepareInitialFrame();

    final rootElement = RenderObjectToWidgetAdapter<RenderBox>(
      container: boundary,
      child: tree,
    ).attachToRenderTree(buildOwner);

    Future<ui.Image> capture() {
      final started = Timeline.now;
      captures++;
      rebuildScheduled = false;
      buildOwner.buildScope(rootElement);
      buildOwner.finalizeTree();
      pipelineOwner.flushLayout();
      pipelineOwner.flushCompositingBits();
      pipelineOwner.flushPaint();
      final image = boundary.toImage(pixelRatio: pixelRatio);
      uiMicros += Timeline.now - started;
      return image;
    }

    Future<int?> signatureOf(ui.Image image) async {
      final (hash, micros) = await _signature(image);
      uiMicros += micros;
      return hash;
    }

    bool waitsForContent() {
      final started = Timeline.now;
      final waiting = _waitsForContent(boundary);
      uiMicros += Timeline.now - started;
      return waiting;
    }

    ui.Image? toDispose;
    try {
      var current = await capture();
      toDispose = current;
      var signature = await signatureOf(current);
      await Future<void>.delayed(Duration.zero);
      var settled = signature != null && !rebuildScheduled && !waitsForContent() && !_paintsDecorationImage(boundary);
      final settling = Stopwatch()..start();
      while (!settled && settling.elapsed < settleTime) {
        if (!rebuildScheduled) await Future<void>.delayed(settleDelay);
        final next = await capture();
        current.dispose();
        current = next;
        toDispose = next;
        final nextSignature = await signatureOf(next);
        settled = nextSignature != null && nextSignature == signature && !rebuildScheduled && !waitsForContent();
        signature = nextSignature;
      }
      final encodeStarted = Timeline.now;
      final data = await current.toByteData(format: ui.ImageByteFormat.png);
      final bytes = data!.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      if (!kReleaseMode) {
        final now = Timeline.now;
        Timeline.instantSync(
          'WidgetRasterizer.render',
          arguments: {
            'captures': captures,
            'settled': settled,
            'priority': request?.priority.name ?? 'none',
            'queueMicros': startedAt - queuedAt,
            'totalMicros': now - startedAt,
            'uiMicros': uiMicros,
            'pngMicros': now - encodeStarted,
            'pngBytes': bytes.length,
            'pixels': current.width * current.height,
          },
        );
      }
      return RasterizedWidget(bytes: bytes, settled: settled);
    } finally {
      toDispose?.dispose();
      RenderObjectToWidgetAdapter<RenderBox>(container: boundary).attachToRenderTree(buildOwner, rootElement);
      buildOwner.buildScope(rootElement);
      buildOwner.finalizeTree();
      pipelineOwner.rootNode = null;
      renderView.dispose();
      pipelineOwner.dispose();
      focusManager.dispose();
      _active--;
      if (waiter.startedAhead) _activeAhead--;
      _startNext();
    }
  }

  static int _active = 0;
  static int _activeAhead = 0;
  static int _queued = 0;
  static final _queue = <_Waiter>[];

  static void _startNext() {
    _queue.removeWhere((waiter) {
      if (waiter.request?.wanted ?? true) return false;
      if (!kReleaseMode) {
        Timeline.instantSync('WidgetRasterizer.dropped', arguments: {'priority': waiter.request?.priority.name});
      }
      waiter.started.complete(false);
      return true;
    });
    while (_active < maxConcurrentRenders && _queue.isNotEmpty) {
      final next = _queue.reduce((a, b) => b.isBefore(a) ? b : a);
      if (next.ahead && _activeAhead >= maxConcurrentAhead) return;
      _queue.remove(next);
      _active++;
      // Counted by the priority it started with: a caller may raise it while the render runs.
      next.startedAhead = next.ahead;
      if (next.startedAhead) _activeAhead++;
      next.started.complete(true);
    }
  }

  /// A hash of what [image] paints, or null when it paints nothing (fully transparent) or cannot be read: two
  /// captures with the same non-null signature show the same thing. Also returns how long the hashing held the
  /// thread, for the timeline.
  static Future<(int?, int)> _signature(ui.Image image) async {
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (data == null) return (null, 0);
    final started = Timeline.now;
    final bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    var hash = 0x811c9dc5;
    for (final byte in bytes) {
      hash = ((hash ^ byte) * 0x01000193) & 0xFFFFFFFF;
    }
    for (var i = 3; i < bytes.length; i += 4) {
      if (bytes[i] != 0) return (hash, Timeline.now - started);
    }
    return (null, Timeline.now - started);
  }

  /// Whether a box decoration paints an image: it paints its color first and the image once loaded, with no rebuild to
  /// tell, so a single capture cannot be trusted.
  static bool _paintsDecorationImage(RenderObject object) {
    if (object case RenderDecoratedBox(decoration: BoxDecoration(image: _?))) return true;
    var found = false;
    object.visitChildren((child) => found = found || _paintsDecorationImage(child));
    return found;
  }

  /// Whether the tree still holds somewhere for something to paint: an image being decoded, or a box taking up
  /// room with nothing in it, which is what an asynchronous painter leaves where its picture will go.
  static bool _waitsForContent(RenderObject root) {
    var waiting = false;
    void visit(RenderObject object) {
      if (waiting) return;
      if (object is RenderImage && object.image == null) {
        waiting = true;
        return;
      }
      if (object is RenderConstrainedBox && object.child == null && !object.size.isEmpty) {
        waiting = true;
        return;
      }
      object.visitChildren(visit);
    }

    visit(root);
    return waiting;
  }
}

/// How urgently the map wants an icon. A render of an icon wanted by several callers takes the most urgent priority.
enum IconPriority {
  /// A generation the map waits for, on screen.
  visible,

  /// A generation the map waits for, out of sight.
  background,

  /// An icon that may be needed later.
  ahead,
}

/// The place of one render in the [WidgetRasterizer] queue: its [priority] (which may rise while it waits) and
/// whether it is still [wanted] when its turn comes.
class RenderRequest {
  IconPriority priority;
  final bool Function()? isWanted;

  RenderRequest({this.priority = IconPriority.visible, this.isWanted});

  bool get wanted => isWanted?.call() ?? true;
}

/// Thrown by [WidgetRasterizer.render] for a render dropped from the queue before it started.
class RasterizationCancelled implements Exception {
  const RasterizationCancelled();

  @override
  String toString() => 'RasterizationCancelled';
}

class _Waiter {
  final RenderRequest? request;
  final int order;

  /// Completes with true when the render may start, false when it was dropped while queued.
  final started = Completer<bool>();
  bool startedAhead = false;

  _Waiter(this.request, this.order);

  bool get ahead => request?.priority == IconPriority.ahead;

  bool isBefore(_Waiter other) {
    final priority = (request?.priority ?? IconPriority.visible).index;
    final otherPriority = (other.request?.priority ?? IconPriority.visible).index;
    return priority != otherPriority ? priority < otherPriority : order < other.order;
  }
}
