import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_unified_map/flutter_unified_map.dart';
import 'package:flutter_unified_map_platform_interface/flutter_unified_map_platform_interface.dart' hide Offset;
import 'package:flutter_unified_map_platform_interface/flutter_unified_map_platform_interface.dart'
    as platform
    show Offset;

import 'support/fake_platform.dart';
import 'support/harness.dart';

void main() {
  late FakeUnifiedMapsPlatform fake;

  setUp(() => fake = installFakePlatform());

  testWidgets('pushes a changed circle radius to the platform', (tester) async {
    await tester.pumpWidget(
      mapApp(
        children: [
          CircleLayer(
            circles: const [
              CircleMarker(point: LatLng(10, 20), radius: 100, useRadiusInMeter: true, key: ValueKey('acc')),
            ],
          ),
        ],
      ),
    );
    fake.ready();
    await settle(tester);
    expect(fake.circles.values.single.radiusMeters, 100);

    await tester.pumpWidget(
      mapApp(
        children: [
          CircleLayer(
            circles: const [
              CircleMarker(point: LatLng(10, 20), radius: 250, useRadiusInMeter: true, key: ValueKey('acc')),
            ],
          ),
        ],
      ),
    );
    await settle(tester);
    expect(fake.circles.values.single.radiusMeters, 250);
  });

  Widget pixelCircles(List<CircleMarker> circles) => mapApp(children: [CircleLayer(circles: circles)]);

  testWidgets('a pixel radius is a marker showing a rasterised disc, not a native circle', (tester) async {
    await tester.pumpWidget(
      pixelCircles(const [
        CircleMarker(point: LatLng(10, 20), radius: 6, borderStrokeWidth: 4, key: ValueKey('dot')),
      ]),
    );
    fake.ready();
    await settle(tester);

    expect(fake.circles, isEmpty);
    final disc = fake.markers.values.single;
    expect(disc.icon.logicalSize, const Size(16, 16), reason: 'the disc plus the outer half of its border');
    expect(disc.anchor, const platform.Offset(0.5, 0.5));
    expect(disc.tappable, isFalse, reason: 'taps on a circle are resolved in Dart, as for a metre circle');
  });

  testWidgets('a pixel circle is left alone when the camera moves', (tester) async {
    await tester.pumpWidget(
      pixelCircles(const [CircleMarker(point: LatLng(0, 0), radius: 8, key: ValueKey('dot'))]),
    );
    fake.ready(camera: const PlatformCamera(center: LatLng(0, 0), zoom: 10));
    await settle(tester);
    final before = fake.markers.values.single;
    final updatesBefore = fake.markerUpdates.length;

    fake.moveTo(const PlatformCamera(center: LatLng(0, 0), zoom: 16));
    await settle(tester);

    expect(fake.markerUpdates.length, updatesBefore, reason: 'nothing to re-send: the disc keeps its pixel size');
    expect(fake.markers.values.single.icon.key, before.icon.key);
  });

  testWidgets('metre and pixel circles of one layer go their own way', (tester) async {
    await tester.pumpWidget(
      pixelCircles(const [
        CircleMarker(point: LatLng(0, 0), radius: 120, useRadiusInMeter: true, key: ValueKey('acc')),
        CircleMarker(point: LatLng(0, 0), radius: 6, key: ValueKey('dot')),
      ]),
    );
    fake.ready();
    await settle(tester);

    expect(fake.circles.values.single.radiusMeters, 120);
    expect(fake.markers.values.single.id, endsWith('/k:dot'));
    expect(
      fake.markers.values.single.zIndex,
      greaterThan(fake.circles.values.single.zIndex),
      reason: 'the disc is listed after the accuracy circle',
    );
  });
}
