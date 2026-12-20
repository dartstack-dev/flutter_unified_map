import 'package:flutter/widgets.dart';
import 'package:flutter_unified_map_platform_interface/flutter_unified_map_platform_interface.dart';

import 'widget_rasterizer.dart';

typedef IconCacheKey = (Object key, Size size, double pixelRatio);

/// Per-map cache of rasterised marker icons, keyed by icon key, logical size and pixel ratio.
///
/// Keeps the [maxEntries] most recently used icons. Every rasterised image gets a unique [PlatformIcon.key],
/// so a diff only re-sends a marker when its image really changed.
///
/// An icon whose widget had not settled at [settleTime] is kept but not treated as final:
/// [lookup] reports it as missing, so the next [resolve] rasterises it again, up to [maxRenderAttempts] times.
/// Without that, a pin captured before its picture was read would stay wrong for the life of the map.
///
/// A render is shared by every caller of [resolve] for the same icon. Callers that pass an [IconDemand] can give it
/// up ([IconDemand.cancel]): a render still queued that no one wants any more is dropped, and its future fails with
/// [RasterizationCancelled]; a render already started completes and is cached.
class IconCache {
  static const maxRenderAttempts = 3;

  static int _nextIconKey = 0;
  static int _rendersInFlight = 0;

  /// Icons being rasterised by every cache, for tests that wait for them.
  @visibleForTesting
  static int get rendersInFlight => _rendersInFlight;

  final int maxEntries;
  final Duration settleTime;
  final _icons = <IconCacheKey, PlatformIcon>{};
  final _pending = <IconCacheKey, _PendingIcon>{};
  final _unsettled = <IconCacheKey, int>{};
  int _epoch = 0;

  IconCache({this.maxEntries = 500, this.settleTime = WidgetRasterizer.maxSettleTime});

  int get length => _icons.length;

  /// Incremented by every [clear]: an icon obtained before is no longer the one the map would rasterise.
  int get epoch => _epoch;

  /// The cached icon, if any, which becomes the most recently used. Null for an icon that did not settle and has
  /// attempts left: the widget may have been waiting on an asset that is read by now.
  PlatformIcon? lookup(Object key, Size size, double pixelRatio) {
    final cacheKey = (key, size, pixelRatio);
    final icon = _icons.remove(cacheKey);
    if (icon == null) return null;
    _icons[cacheKey] = icon;
    final attempts = _unsettled[cacheKey];
    if (attempts != null && attempts < maxRenderAttempts) return null;
    return icon;
  }

  Future<PlatformIcon> resolve({
    required Object key,
    required Widget child,
    required Size size,
    required double pixelRatio,
    BuildContext? context,
    IconDemand? demand,
    IconPriority priority = IconPriority.visible,
  }) {
    final cached = lookup(key, size, pixelRatio);
    if (cached != null) return Future.value(cached);
    final cacheKey = (key, size, pixelRatio);
    var pending = _pending[cacheKey];
    // Given up by every caller: the queue drops it, or already has, so joining it would lose the icon.
    if (pending != null && !pending.request.wanted) pending = null;
    final fresh = pending == null;
    pending ??= _pending[cacheKey] = _PendingIcon(priority);
    if (priority.index < pending.request.priority.index) pending.request.priority = priority;
    // Before the render starts: the queue asks right away whether it is wanted.
    if (demand == null) {
      pending.unowned = true;
    } else {
      pending.demands.add(demand);
    }
    if (fresh) pending.future = _render(cacheKey, child, context, pending);
    return pending.future;
  }

  Future<PlatformIcon> _render(IconCacheKey cacheKey, Widget child, BuildContext? context, _PendingIcon pending) async {
    final (_, size, pixelRatio) = cacheKey;
    final epoch = _epoch;
    _rendersInFlight++;
    try {
      final raster = await WidgetRasterizer.render(
        child,
        logicalSize: size,
        pixelRatio: pixelRatio,
        context: context,
        settleTime: settleTime,
        request: pending.request,
      );
      final icon = PlatformIcon(
        key: 'i${_nextIconKey++}',
        bytes: raster.bytes,
        logicalSize: size,
        pixelRatio: pixelRatio,
      );
      if (epoch == _epoch) {
        _icons[cacheKey] = icon;
        if (raster.settled) {
          _unsettled.remove(cacheKey);
        } else {
          _unsettled[cacheKey] = (_unsettled[cacheKey] ?? 0) + 1;
        }
        while (_icons.length > maxEntries) {
          final evicted = _icons.keys.first;
          _icons.remove(evicted);
          _unsettled.remove(evicted);
        }
      }
      return icon;
    } finally {
      _rendersInFlight--;
      if (identical(_pending[cacheKey], pending)) _pending.remove(cacheKey);
    }
  }

  /// Empties the cache. Renders still in flight complete for their callers but are not cached.
  void clear() {
    _epoch++;
    _icons.clear();
    _pending.clear();
    _unsettled.clear();
  }
}

/// A caller's interest in the icons it asked [IconCache.resolve] for, until it [cancel]s it.
class IconDemand {
  bool _cancelled = false;

  bool get cancelled => _cancelled;

  void cancel() => _cancelled = true;
}

class _PendingIcon {
  final demands = <IconDemand>{};
  bool unowned = false;
  late final RenderRequest request;
  late final Future<PlatformIcon> future;

  _PendingIcon(IconPriority priority) {
    request = RenderRequest(priority: priority, isWanted: () => unowned || demands.any((d) => !d.cancelled));
  }
}
