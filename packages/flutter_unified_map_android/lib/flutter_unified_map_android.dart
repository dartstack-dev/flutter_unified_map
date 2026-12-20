import 'dart:typed_data';

import 'package:flutter/foundation.dart' show Factory, visibleForTesting;
import 'package:flutter/gestures.dart' show OneSequenceGestureRecognizer;
import 'package:flutter/rendering.dart' show PlatformViewHitTestBehavior;
import 'package:flutter/services.dart'
    show AndroidViewController, BinaryMessenger, MethodChannel, PlatformViewsService, StandardMethodCodec;
import 'package:flutter/widgets.dart'
    show AndroidView, AndroidViewSurface, PlatformViewLink, TextDirection, Widget, WidgetsBinding;
import 'package:flutter_unified_map_platform_interface/flutter_unified_map_platform_interface.dart';

import 'src/conversions.dart';
import 'src/map_event_relay.dart';
import 'src/messages.g.dart';

export 'src/messages.g.dart' show UnifiedMapsFlutterApi, UnifiedMapsHostApi;

/// Android implementation of [UnifiedMapsPlatform] on the Google Maps SDK for Android.
class UnifiedMapsAndroid extends UnifiedMapsPlatform {
  /// Talks to the native side through [binaryMessenger] (the default one when null); tests pass a fake [hostApi].
  UnifiedMapsAndroid({@visibleForTesting UnifiedMapsHostApi? hostApi, BinaryMessenger? binaryMessenger})
    : _hostApi = hostApi ?? UnifiedMapsHostApi(binaryMessenger: binaryMessenger),
      _binaryMessenger = binaryMessenger;

  /// The platform view type registered by the Kotlin plugin.
  static const String viewType = 'flutter_unified_map_android/map';

  /// Makes this the [UnifiedMapsPlatform]; called by the generated plugin registrant.
  static void registerWith() {
    UnifiedMapsPlatform.instance = UnifiedMapsAndroid();
  }

  final UnifiedMapsHostApi _hostApi;
  final BinaryMessenger? _binaryMessenger;
  bool _listening = false;

  /// Composes the map with hybrid composition (the default) rather than texture layer hybrid composition (`false`),
  /// as `google_maps_flutter`'s `useAndroidViewSurface` does. The `MapView` then sits in the native view hierarchy:
  /// its frames are no longer copied into a Flutter frame, which lightens the main thread and shortens the slowest
  /// touch-to-pixel latencies. The Google Maps SDK still draws into a `TextureView` that the window composes on the
  /// next vsync, so the median latency does not change. Flutter documents a loss of Flutter FPS on underpowered
  /// devices in this mode (raster and platform threads merged). Set it before the first `UnifiedMap` is built; it
  /// is read once per view.
  bool useAndroidViewSurface = true;

  /// Runs the Google Maps SDK's first initialisation now instead of when the first map is shown, as
  /// `google_maps_flutter`'s `warmup` does. It briefly blocks the Android main thread: call it once, after
  /// `WidgetsFlutterBinding.ensureInitialized()`, at a moment when a dropped frame does not show (a splash screen).
  /// Does nothing without an API key or Google Play services.
  Future<void> warmup() => MethodChannel(
    'flutter_unified_map_android/warmup',
    const StandardMethodCodec(),
    _binaryMessenger,
  ).invokeMethod<void>('warmup');

  // registerWith runs from the plugin registrant before main(), when the default messenger does not exist yet.
  void _listen() {
    if (_listening) return;
    _listening = true;
    UnifiedMapsFlutterApi.setUp(_relay, binaryMessenger: _binaryMessenger);
  }

  final MapEventRelay _relay = MapEventRelay();

  /// Receives the native events; tests call it directly.
  @visibleForTesting
  UnifiedMapsFlutterApi get flutterApi => _relay;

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
    _disposed.remove(viewId);
    final creationParams = <Object?>[viewId, toPMapOptions(options)];
    if (!useAndroidViewSurface) {
      return AndroidView(
        viewType: viewType,
        creationParams: creationParams,
        creationParamsCodec: UnifiedMapsHostApi.pigeonChannelCodec,
        gestureRecognizers: gestureRecognizers,
        layoutDirection: TextDirection.ltr,
      );
    }
    return PlatformViewLink(
      viewType: viewType,
      surfaceFactory: (context, controller) => AndroidViewSurface(
        controller: controller as AndroidViewController,
        gestureRecognizers: gestureRecognizers ?? const {},
        hitTestBehavior: PlatformViewHitTestBehavior.opaque,
      ),
      onCreatePlatformView: (params) =>
          PlatformViewsService.initExpensiveAndroidView(
              id: params.id,
              viewType: viewType,
              layoutDirection: TextDirection.ltr,
              creationParams: creationParams,
              creationParamsCodec: UnifiedMapsHostApi.pigeonChannelCodec,
              onFocus: () => params.onFocusChanged(true),
            )
            ..addOnPlatformViewCreatedListener(params.onPlatformViewCreated)
            ..create(),
    );
  }

  @override
  Future<void> dispose(int viewId) async {
    _disposed.add(viewId);
    _icons.remove(viewId);
    _markerQueues.remove(viewId)?.close();
    _relay.close(viewId);
    await _hostApi.dispose(viewId);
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
    if (_disposed.contains(viewId)) return Future.value();
    final book = _icons.putIfAbsent(viewId, NativeIconBook.new);
    final added = updates.added.map(toPMarker).toList(growable: false);
    final changed = updates.changed.map(toPMarker).toList(growable: false);
    final pTransition = transition == null ? null : toPMarkerTransition(transition);
    return _markerQueues.putIfAbsent(viewId, _MarkerQueue.new).enqueue(() async {
      // Applied in the queue so that, when an earlier update failed, this one sends its icons again.
      final (:send, :drop) = book.apply(updates);
      try {
        if (send.isNotEmpty) await _hostApi.registerIcons(viewId, send.map(toPIcon).toList(growable: false));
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
  void setTileLoader(int viewId, PlatformTileLoader loader) => _relay.setTileLoader(viewId, loader);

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
    return _disposed.contains(viewId) ? const Stream<PlatformMapEvent>.empty() : _relay.events(viewId);
  }
}

/// flutter_unified_map_apple has its own queue for the same reason; the platform interface is where both belong.
///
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

  void close() => _closed = true;
}
