import 'dart:async';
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
/// It is captured every [settleDelay] until two consecutive captures paint exactly the same thing and nothing is
/// pending, for at most `settleTime` ([maxSettleTime] by default). Comparing captures is what catches a widget
/// that rebuilds after its first frame; a capture that paints nothing at all never counts as settled, since the
/// widget is then still waiting for something.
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
/// while the caller's element is still the one that asked.
abstract class WidgetRasterizer {
  static const maxConcurrentRenders = 4;
  static const settleDelay = Duration(milliseconds: 16);
  static const maxSettleTime = Duration(milliseconds: 2000);

  static Future<RasterizedWidget> render(
    Widget widget, {
    required Size logicalSize,
    required double pixelRatio,
    BuildContext? context,
    Duration settleTime = maxSettleTime,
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

    await _acquire();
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
      rebuildScheduled = false;
      buildOwner.buildScope(rootElement);
      buildOwner.finalizeTree();
      pipelineOwner.flushLayout();
      pipelineOwner.flushCompositingBits();
      pipelineOwner.flushPaint();
      return boundary.toImage(pixelRatio: pixelRatio);
    }

    ui.Image? toDispose;
    try {
      var current = await capture();
      toDispose = current;
      var signature = await _signature(current);
      await Future<void>.delayed(Duration.zero);
      var settled = false;
      final deadline = DateTime.now().add(settleTime);
      while (!settled && DateTime.now().isBefore(deadline)) {
        if (!rebuildScheduled) await Future<void>.delayed(settleDelay);
        final next = await capture();
        current.dispose();
        current = next;
        toDispose = next;
        final nextSignature = await _signature(next);
        settled =
            nextSignature != null && nextSignature == signature && !rebuildScheduled && !_waitsForContent(boundary);
        signature = nextSignature;
      }
      final data = await current.toByteData(format: ui.ImageByteFormat.png);
      final bytes = data!.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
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
      _release();
    }
  }

  static int _active = 0;
  static final _waiting = <Completer<void>>[];

  static Future<void> _acquire() {
    if (_active < maxConcurrentRenders) {
      _active++;
      return Future.value();
    }
    final completer = Completer<void>();
    _waiting.add(completer);
    return completer.future;
  }

  static void _release() {
    if (_waiting.isEmpty) {
      _active--;
      return;
    }
    _waiting.removeAt(0).complete();
  }

  /// A hash of what [image] paints, or null when it paints nothing (fully transparent) or cannot be read: two
  /// captures with the same non-null signature show the same thing.
  static Future<int?> _signature(ui.Image image) async {
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (data == null) return null;
    final bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    var hash = 0x811c9dc5;
    for (final byte in bytes) {
      hash = ((hash ^ byte) * 0x01000193) & 0xFFFFFFFF;
    }
    for (var i = 3; i < bytes.length; i += 4) {
      if (bytes[i] != 0) return hash;
    }
    return null;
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
