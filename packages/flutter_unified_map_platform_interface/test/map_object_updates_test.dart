import 'dart:typed_data';

import 'package:flutter/widgets.dart' show Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_unified_map_platform_interface/flutter_unified_map_platform_interface.dart';

void main() {
  test('from separates added, changed and removed objects by id and equality', () {
    final originalA = _marker('a', 'icon-a');
    final changedA = _marker('a', 'icon-b');
    final b = _marker('b', 'icon-b');
    final c = _marker('c', 'icon-c');

    final updates = MapObjectUpdates.from({'a': originalA, 'b': b}, {'a': changedA, 'c': c});

    expect(updates.added, [c]);
    expect(updates.changed, [changedA]);
    expect(updates.removedIds, ['b']);
    expect(updates.isNotEmpty, isTrue);
  });

  test('from returns an empty diff for equal objects', () {
    final a = _marker('a', 'icon-a');
    final b = _marker('b', 'icon-b');
    final previous = {'a': a, 'b': b};

    final updates = MapObjectUpdates.from(previous, Map.of(previous));

    expect(updates.isEmpty, isTrue);
    expect(updates.added, isEmpty);
    expect(updates.changed, isEmpty);
    expect(updates.removedIds, isEmpty);
  });
}

PlatformMarker _marker(String id, String iconKey) => PlatformMarker(
  id: id,
  position: const LatLng(46, 2),
  icon: PlatformIcon(key: iconKey, bytes: Uint8List(0), logicalSize: const Size(10, 10), pixelRatio: 1),
);
