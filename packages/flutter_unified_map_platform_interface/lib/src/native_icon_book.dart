import 'package:flutter/widgets.dart';

import 'types/map_object_updates.dart';
import 'types/platform_icon.dart';
import 'types/platform_marker.dart';

/// Which icons a view's native side holds. The native side keeps every icon it was sent until `unregisterIcons`
/// drops it, so the icons no marker references any more stay there, least recently used first, up to
/// [retainedBytes] of decoded pixels: a cluster icon that comes back after a zoom round trip is not decoded again.
/// Under memory pressure they are all dropped ([purge]).
class NativeIconBook {
  static const retainedBytes = 16 << 20;

  /// The keys the native side holds, with their decoded size in bytes, least recently used first.
  final Map<String, int> _held = {};
  final Map<String, String> _keyByMarker = {};

  /// Records [updates]: the icons to register before them, the keys to unregister after them.
  ({List<PlatformIcon> send, List<String> drop}) apply(MapObjectUpdates<PlatformMarker> updates) {
    final placed = [...updates.changed, ...updates.added];
    final send = <String, PlatformIcon>{};
    for (final marker in placed) {
      final key = marker.icon.key;
      final bytes = _held.remove(key);
      if (bytes == null) send[key] = marker.icon;
      _held[key] = bytes ?? _decodedBytes(marker.icon);
    }
    for (final id in updates.removedIds) {
      final key = _keyByMarker.remove(id);
      if (key != null) _touch(key);
    }
    for (final marker in placed) {
      final previous = _keyByMarker[marker.id];
      _keyByMarker[marker.id] = marker.icon.key;
      if (previous != null && previous != marker.icon.key) _touch(previous);
    }
    return (send: send.values.toList(growable: false), drop: _trim(retainedBytes));
  }

  /// Every icon no marker references, to unregister.
  List<String> purge() => _trim(0);

  /// After a failed call the native state is unknown: the next updates send their icons again.
  void reset() => _held.clear();

  /// An icon just released is the last one to drop.
  void _touch(String key) {
    final bytes = _held.remove(key);
    if (bytes != null) _held[key] = bytes;
  }

  /// Forgets the least recently used icons no marker references until the others fit in [budget] bytes.
  List<String> _trim(int budget) {
    final used = _keyByMarker.values.toSet();
    final unused = [
      for (final key in _held.keys)
        if (!used.contains(key)) key,
    ];
    var bytes = unused.fold(0, (sum, key) => sum + _held[key]!);
    final drop = <String>[];
    for (final key in unused) {
      if (bytes <= budget) break;
      bytes -= _held.remove(key)!;
      drop.add(key);
    }
    return drop;
  }

  static int _decodedBytes(PlatformIcon icon) =>
      (icon.logicalSize.width * icon.pixelRatio).ceil() * (icon.logicalSize.height * icon.pixelRatio).ceil() * 4;
}

/// Calls [onPressure] when the system runs low on memory.
class MemoryPressureObserver with WidgetsBindingObserver {
  final void Function() onPressure;

  MemoryPressureObserver(this.onPressure);

  @override
  void didHaveMemoryPressure() => onPressure();
}
