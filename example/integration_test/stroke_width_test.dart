import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_unified_map/flutter_unified_map.dart';
import 'package:integration_test/integration_test.dart';

import 'apple_test_support.dart';
import 'support/pixels.dart';

void _log(String message) => debugPrint('[stroke] $message');

const _solidColor = Color(0xFFFF0000);
const _dashedColor = Color(0xFF0000FF);
const _borderColor = Color(0xFF00C000);

const _solidLat = 3.0;
const _dashedLat = 0.0;
const _polygonTopLat = -3.0;
const _polygonBottomLat = -6.0;
const _halfSpanLng = 30.0;

const _solidWidth = 6.0;
const _dashedWidth = 6.0;
const _dashOn = 12.0;
const _dashOff = 8.0;
const _polygonBorderWidth = 4.0;

/// How far a measured width may be from the asked-for one, in physical pixels. Antialiasing spreads a stroke over
/// a fraction of a pixel at each edge, and a backend may round the width to whole pixels.
const _tolerance = 1.6;

List<LatLng> _horizontal(double latitude) =>
    const [-_halfSpanLng, _halfSpanLng].map((longitude) => LatLng(latitude, longitude)).toList();

/// Strokes have to come out the same width on every backend: Google takes screen pixels and MapKit points, and
/// Core Graphics stretches each dash by a round cap while Google does not. The map draws horizontal strokes of
/// known widths over a plain background and they are measured back out of a snapshot, in physical pixels.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('strokes are drawn at the width they were given', (tester) async {
    final controller = MapController();
    addTearDown(controller.dispose);
    var ready = false;

    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(
          body: UnifiedMap(
            mapController: controller,
            options: MapOptions(
              initialCenter: const LatLng(0, 0),
              initialZoom: 5,
              mapStyle: MapStyle.none,
              backgroundColor: const Color(0xFFFFFFFF),
              onMapReady: () => ready = true,
            ),
            children: [
              PolygonLayer(
                polygons: [
                  Polygon(
                    points: [
                      const LatLng(_polygonTopLat, -_halfSpanLng),
                      const LatLng(_polygonTopLat, _halfSpanLng),
                      const LatLng(_polygonBottomLat, _halfSpanLng),
                      const LatLng(_polygonBottomLat, -_halfSpanLng),
                    ],
                    color: const Color(0x00000000),
                    borderColor: _borderColor,
                    borderStrokeWidth: _polygonBorderWidth,
                  ),
                ],
              ),
              PolylineLayer(
                polylines: [
                  Polyline(points: _horizontal(_solidLat), color: _solidColor, strokeWidth: _solidWidth),
                  Polyline(
                    points: _horizontal(_dashedLat),
                    color: _dashedColor,
                    strokeWidth: _dashedWidth,
                    pattern: StrokePattern.dashed(segments: const [_dashOn, _dashOff]),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    expect(await pumpUntil(tester, () => ready, const Duration(seconds: 30)), isTrue, reason: 'map ready');
    await pumpFor(tester, const Duration(seconds: 2));

    final bytes = await controller.takeSnapshot();
    expect(bytes, isNotNull, reason: 'the backend can snapshot what it draws');
    final image = await decodePng(bytes!);
    final camera = controller.camera;
    final ratio = image.width / camera.nonRotatedSize.width;
    _log('snapshot ${image.width}x${image.height} for ${camera.nonRotatedSize} (ratio $ratio), camera $camera');

    int physicalY(double latitude) => (camera.latLngToScreenOffset(LatLng(latitude, 0)).dy * ratio).round();
    final centerX = (camera.latLngToScreenOffset(const LatLng(0, 0)).dx * ratio).round();
    int window(double logical) => (logical * ratio).round();

    // The solid line: one run across it is its drawn width.
    final solidRuns = runsAlong(
      image,
      _solidColor,
      column: centerX,
      from: physicalY(_solidLat) - window(20),
      to: physicalY(_solidLat) + window(20),
    );
    _log('solid runs at x=$centerX: $solidRuns (expected one of ${_solidWidth * ratio})');
    expect(solidRuns, hasLength(1), reason: 'one solid stroke around y=${physicalY(_solidLat)}');
    expect(solidRuns.single.length, closeTo(_solidWidth * ratio, _tolerance), reason: 'solid stroke width');

    // The polygon's top edge, stroked across the edge, half of it inside the ring.
    final borderRuns = runsAlong(
      image,
      _borderColor,
      column: centerX,
      from: physicalY(_polygonTopLat) - window(20),
      to: physicalY(_polygonTopLat) + window(20),
    );
    _log('polygon border runs: $borderRuns (expected one of ${_polygonBorderWidth * ratio})');
    expect(borderRuns, hasLength(1), reason: 'one border stroke on the polygon edge');
    expect(borderRuns.single.length, closeTo(_polygonBorderWidth * ratio, _tolerance), reason: 'polygon border width');

    // The dashed line, read along its own direction: painted runs and the gaps between them.
    final dashedY = physicalY(_dashedLat);
    final across = runsAlong(
      image,
      _dashedColor,
      column: centerX,
      from: dashedY - window(20),
      to: dashedY + window(20),
    );
    _log('dashed runs across at x=$centerX: $across');
    final dashes = runsAlong(
      image,
      _dashedColor,
      row: across.isEmpty ? dashedY : across.single.start + across.single.length ~/ 2,
      from: centerX - window(120),
      to: centerX + window(120),
    );
    // The first and last runs are cut by the window, so only the ones between them are whole.
    final whole = dashes.length > 2 ? dashes.sublist(1, dashes.length - 1) : <({int start, int length})>[];
    final gaps = [
      for (var i = 1; i < dashes.length; i++) dashes[i].start - (dashes[i - 1].start + dashes[i - 1].length),
    ];
    _log(
      'dashes: ${whole.map((r) => r.length).toList()}, gaps: $gaps (expected ${_dashOn * ratio} on, ${_dashOff * ratio} off)',
    );
    expect(whole, isNotEmpty, reason: 'the dashed line is drawn as separate runs');
    for (final dash in whole) {
      expect(dash.length, closeTo(_dashOn * ratio, _tolerance), reason: 'painted dash length');
    }
    for (final gap in gaps.sublist(0, gaps.length - 1)) {
      expect(gap, closeTo(_dashOff * ratio, _tolerance), reason: 'gap between dashes');
    }
  }, timeout: const Timeout(Duration(minutes: 2)));
}
