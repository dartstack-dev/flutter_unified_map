import 'dart:typed_data';

import 'package:flutter/widgets.dart' show Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_unified_map_platform_interface/flutter_unified_map_platform_interface.dart';

void main() {
  test('sends each distinct icon once, including icons shared by markers', () {
    final book = NativeIconBook();
    final a = _icon('a');
    final b = _icon('b');

    final first = book.apply(MapObjectUpdates(added: [_marker('1', a), _marker('2', a), _marker('3', b)]));
    expect(first.send.map((icon) => icon.key), ['a', 'b']);
    expect(first.drop, isEmpty);

    final moved = book.apply(MapObjectUpdates(changed: [_marker('1', a)]));
    expect(moved.send, isEmpty);

    final changed = book.apply(MapObjectUpdates(changed: [_marker('1', b)]));
    expect(changed.send, isEmpty);
    expect(changed.drop, isEmpty);
  });

  test('purge drops only unreferenced icons and reset forces the next icons to be sent', () {
    final book = NativeIconBook();
    final a = _icon('a');
    final b = _icon('b');
    book.apply(MapObjectUpdates(added: [_marker('1', a), _marker('2', b)]));
    book.apply(const MapObjectUpdates(removedIds: ['1']));

    expect(book.purge(), ['a']);
    expect(book.purge(), isEmpty);

    final readded = book.apply(MapObjectUpdates(added: [_marker('3', a)]));
    expect(readded.send.map((icon) => icon.key), ['a']);

    book.reset();
    final afterReset = book.apply(MapObjectUpdates(changed: [_marker('2', b), _marker('3', a)]));
    expect(afterReset.send.map((icon) => icon.key), ['b', 'a']);
    expect(book.purge(), isEmpty);
  });

  test('drops least recently used unreferenced icons beyond the retained budget', () {
    final book = NativeIconBook();
    final a = _icon('a', width: 1024, height: 2048);
    final b = _icon('b', width: 1024, height: 2048);
    final c = _icon('c', width: 1024, height: 2048);
    final d = _icon('d', width: 1024, height: 2048);
    book.apply(MapObjectUpdates(added: [_marker('a', a), _marker('b', b)]));
    book.apply(const MapObjectUpdates(removedIds: ['a']));
    book.apply(MapObjectUpdates(added: [_marker('c', c)]));

    final result = book.apply(MapObjectUpdates(added: [_marker('d', d)], removedIds: const ['b', 'c']));
    expect(result.send.map((icon) => icon.key), ['d']);
    expect(result.drop, ['a']);

    final next = book.apply(const MapObjectUpdates(removedIds: ['d']));
    expect(next.drop, ['b']);
  });

  test('MemoryPressureObserver forwards the system callback', () {
    var calls = 0;
    final observer = MemoryPressureObserver(() => calls++);

    observer.didHaveMemoryPressure();

    expect(calls, 1);
  });
}

PlatformIcon _icon(String key, {double width = 10, double height = 10}) =>
    PlatformIcon(key: key, bytes: Uint8List(0), logicalSize: Size(width, height), pixelRatio: 1);

PlatformMarker _marker(String id, PlatformIcon icon) =>
    PlatformMarker(id: id, position: const LatLng(46, 2), icon: icon);
