import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show Factory, TargetPlatform, defaultTargetPlatform;
import 'package:flutter/gestures.dart' show OneSequenceGestureRecognizer;
import 'package:flutter/services.dart' show BinaryMessenger;
import 'package:flutter/widgets.dart' show AppKitView, UiKitView, Widget, WidgetsBinding;
import 'package:flutter_unified_map_platform_interface/flutter_unified_map_platform_interface.dart';

import 'src/conversions.dart';
import 'src/flutter_api_handler.dart';
import 'src/messages.g.dart';

/// iOS and macOS implementation of [UnifiedMapsPlatform] on Apple MapKit.
///
/// Apps depend on `flutter_unified_map`, which picks this package on iOS and macOS; they do not use this class.
class UnifiedMapsApple extends UnifiedMapsPlatform {
  UnifiedMapsApple({UnifiedMapsHostApi? hostApi, BinaryMessenger? binaryMessenger})
    : _hostApi = hostApi ?? UnifiedMapsHostApi(binaryMessenger: binaryMessenger),
      _binaryMessenger = binaryMessenger;

  /// The platform view type registered by the native plugin.
  static const String viewType = 'flutter_unified_map_apple/map';

  /// Makes this class the [UnifiedMapsPlatform] instance; called by the Flutter plugin registrant.
  static void registerWith() {
    UnifiedMapsPlatform.instance = UnifiedMapsApple();
  }

  final UnifiedMapsHostApi _hostApi;
  final BinaryMessenger? _binaryMessenger;
  bool _listening = false;

  // registerWith runs from the plugin registrant before main(), when the default messenger does not exist yet.
  void _listen() {
    if (_listening) return;
    _listening = true;
    UnifiedMapsFlutterApi.setUp(
      FlutterApiHandler(_emit, (viewId) => _tileLoaders[viewId]),
      binaryMessenger: _binaryMessenger,
    );
  }

  final Map<int, StreamController<PlatformMapEvent>> _controllers = {};
  final Map<int, PlatformTileLoader> _tileLoaders = {};
  final Map<int, NativeIconBook> _icons = {};
  final Map<int, _MarkerQueue> _markerQueues = {};
  final Set<int> _disposed = {};
  MemoryPressureObserver? _memoryPressure;

  void _purgeIcons() {
    for (final MapEntry(key: viewId, value: book) in _icons.entries) {
      _markerQueues
          .putIfAbsent(viewId, _MarkerQueue.new)
          .enqueue(() async {
            final drop = book.purge();
            if (drop.isNotEmpty) await _hostApi.unregisterIcons(viewId, drop);
          })
          .catchError((Object _) => book.reset());
    }
  }

  StreamController<PlatformMapEvent> _controller(int viewId) =>
      _controllers.putIfAbsent(viewId, () => StreamController<PlatformMapEvent>.broadcast());

  void _emit(PlatformMapEvent event) {
    final controller = _controllers[event.viewId];
    if (controller == null || controller.isClosed) return;
    controller.add(event);
  }

  @override
  Widget buildView({
    required int viewId,
    required PlatformMapOptions options,
    Set<Factory<OneSequenceGestureRecognizer>>? gestureRecognizers,
  }) {
    _listen();
    // Here rather than in _listen: a view is being built, so the binding exists.
    if (_memoryPressure == null) {
      WidgetsBinding.instance.addObserver(_memoryPressure = MemoryPressureObserver(_purgeIcons));
    }
    final creationParams = <Object?>[viewId, toPMapOptions(options)];
    if (defaultTargetPlatform == TargetPlatform.macOS) {
      return AppKitView(
        viewType: viewType,
        creationParams: creationParams,
        creationParamsCodec: UnifiedMapsHostApi.pigeonChannelCodec,
        gestureRecognizers: gestureRecognizers,
      );
    }
    return UiKitView(
      viewType: viewType,
      creationParams: creationParams,
      creationParamsCodec: UnifiedMapsHostApi.pigeonChannelCodec,
      gestureRecognizers: gestureRecognizers,
    );
  }

  @override
  Future<void> dispose(int viewId) async {
    _disposed.add(viewId);
    _icons.remove(viewId);
    _markerQueues.remove(viewId)?.close();
    _tileLoaders.remove(viewId);
    final controller = _controllers.remove(viewId);
    try {
      await _hostApi.dispose(viewId);
    } finally {
      await controller?.close();
    }
  }

  @override
  Future<void> updateOptions(int viewId, PlatformMapOptions options) =>
      _hostApi.updateOptions(viewId, toPMapOptions(options));

  @override
  Future<void> updateMarkers(
    int viewId,
    MapObjectUpdates<PlatformMarker> updates, {
    PlatformMarkerTransition? transition,
  }) {
    if (_disposed.contains(viewId)) return Future<void>.value();
    final book = _icons.putIfAbsent(viewId, NativeIconBook.new);
    final added = updates.added.map(toPMarker).toList(growable: false);
    final changed = updates.changed.map(toPMarker).toList(growable: false);
    final pTransition = transition == null ? null : toPMarkerTransition(transition);
    final queue = _markerQueues.putIfAbsent(viewId, _MarkerQueue.new);
    return queue.enqueue(() async {
      // Applied in the queue so that, when an earlier update failed, this one sends its icons again.
      final (:send, :drop) = book.apply(updates);
      try {
        if (send.isNotEmpty) await _hostApi.registerIcons(viewId, send.map(toPIcon).toList(growable: false));
        if (queue.isClosed) return;
        await _hostApi.updateMarkers(viewId, added, changed, updates.removedIds, pTransition);
        if (drop.isNotEmpty) await _hostApi.unregisterIcons(viewId, drop);
      } catch (_) {
        book.reset();
        rethrow;
      }
    });
  }

  @override
  Future<void> updatePolylines(int viewId, MapObjectUpdates<PlatformPolyline> updates) => _hostApi.updatePolylines(
    viewId,
    updates.added.map(toPPolyline).toList(growable: false),
    updates.changed.map(toPPolyline).toList(growable: false),
    updates.removedIds,
  );

  @override
  Future<void> updatePolygons(int viewId, MapObjectUpdates<PlatformPolygon> updates) => _hostApi.updatePolygons(
    viewId,
    updates.added.map(toPPolygon).toList(growable: false),
    updates.changed.map(toPPolygon).toList(growable: false),
    updates.removedIds,
  );

  @override
  Future<void> updateCircles(int viewId, MapObjectUpdates<PlatformCircle> updates) => _hostApi.updateCircles(
    viewId,
    updates.added.map(toPCircle).toList(growable: false),
    updates.changed.map(toPCircle).toList(growable: false),
    updates.removedIds,
  );

  @override
  Future<void> updateTileLayers(int viewId, MapObjectUpdates<PlatformTileLayer> updates) => _hostApi.updateTileLayers(
    viewId,
    updates.added.map(toPTileLayer).toList(growable: false),
    updates.changed.map(toPTileLayer).toList(growable: false),
    updates.removedIds,
  );

  @override
  Future<void> updateGroundOverlays(int viewId, MapObjectUpdates<PlatformGroundOverlay> updates) async {
    final images = {
      for (final overlay in [...updates.added, ...updates.changed]) overlay.image.key: overlay.image,
    };
    if (images.isNotEmpty) await _hostApi.registerIcons(viewId, images.values.map(toPIcon).toList(growable: false));
    await _hostApi.updateGroundOverlays(
      viewId,
      updates.added.map(toPGroundOverlay).toList(growable: false),
      updates.changed.map(toPGroundOverlay).toList(growable: false),
      updates.removedIds,
    );
  }

  @override
  Future<void> resetTileLayer(int viewId, String tileLayerId) => _hostApi.resetTileLayer(viewId, tileLayerId);

  @override
  void setTileLoader(int viewId, PlatformTileLoader loader) => _tileLoaders[viewId] = loader;

  @override
  Future<void> moveCamera(int viewId, PlatformCameraUpdate update, {Duration? animation}) =>
      _hostApi.moveCamera(viewId, toPCameraUpdate(update), animation?.inMilliseconds);

  @override
  Future<void> stopCamera(int viewId) => _hostApi.stopCamera(viewId);

  @override
  Future<PlatformCamera> getCamera(int viewId) async => fromPCamera(await _hostApi.getCamera(viewId));

  @override
  Future<PlatformLatLngBounds> getVisibleRegion(int viewId) async =>
      fromPBounds(await _hostApi.getVisibleRegion(viewId));

  @override
  Future<Offset> toScreen(int viewId, LatLng position) async =>
      fromPPoint(await _hostApi.toScreen(viewId, toPLatLng(position)));

  @override
  Future<LatLng> toLatLng(int viewId, Offset screenPoint) async =>
      fromPLatLng(await _hostApi.toLatLng(viewId, toPPoint(screenPoint)));

  @override
  Future<Uint8List?> takeSnapshot(int viewId) => _hostApi.takeSnapshot(viewId);

  @override
  Stream<PlatformMapEvent> events(int viewId) {
    _listen();
    return _disposed.contains(viewId) ? const Stream<PlatformMapEvent>.empty() : _controller(viewId).stream;
  }
}

/// Runs a view's marker updates one after the other: each sends `registerIcons` then `updateMarkers`, and an update
/// that starts after an earlier one awaited its icons would otherwise reach the native side first.
class _MarkerQueue {
  Future<void> _tail = Future.value();
  bool _closed = false;

  Future<void> enqueue(Future<void> Function() send) {
    final result = _tail.then((_) => _closed ? null : send());
    _tail = result.catchError((Object _) {});
    return result;
  }

  bool get isClosed => _closed;

  void close() => _closed = true;
}
