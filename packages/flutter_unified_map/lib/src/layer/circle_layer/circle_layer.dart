import 'package:flutter/widgets.dart';

import '../../map/conversions.dart';
import '../marker_layer/marker_publisher.dart';
import '../shared/hit_test.dart';
import '../shared/layer_hit_result.dart';
import '../shared/map_layer_state.dart';
import 'circle_icon.dart';
import 'circle_marker.dart';

/// flutter_map's `CircleLayer`. [optimizeRadiusInMeters] tunes flutter_map's painter and only applies on the
/// flutter_map backend.
class CircleLayer<R extends Object> extends StatefulWidget {
  final List<CircleMarker<R>> circles;
  final LayerHitNotifier<R>? hitNotifier;
  final bool optimizeRadiusInMeters;

  const CircleLayer({super.key, required this.circles, this.hitNotifier, this.optimizeRadiusInMeters = false});

  @override
  State<CircleLayer<R>> createState() => _CircleLayerState<R>();
}

class _CircleLayerState<R extends Object> extends MapLayerState<CircleLayer<R>> {
  late final _publisher = MarkerPublisher(layerId);

  var _synced = <CircleMarker<R>>[];

  @override
  bool updateShouldSync(CircleLayer<R> oldWidget) =>
      !sameItems(_synced, widget.circles) || oldWidget.hitNotifier != widget.hitNotifier;

  @override
  void sync() {
    _synced = List.of(widget.circles);
    final ids = [for (final (i, circle) in widget.circles.indexed) objectId(circle.key, i)];
    assert(ids.toSet().length == ids.length, 'CircleLayer: two circles have the same key');
    final layerZIndex = host.registry.zIndexOf(layerId);
    final shapes = <(CircleMarker<R>, String, double)>[];
    final markers = <MarkerSpec>[];
    for (var i = 0; i < widget.circles.length; i++) {
      final circle = widget.circles[i];
      final zIndex = host.registry.shapeZIndexOf(layerId, i, widget.circles.length);
      if (circle.useRadiusInMeter) {
        shapes.add((circle, ids[i], zIndex));
      } else {
        markers.add(
          MarkerSpec(
            id: ids[i],
            position: circle.point,
            iconKey: circleIconKey(circle),
            child: CircleIcon(
              radius: circle.radius,
              color: circle.color,
              borderStrokeWidth: circle.borderStrokeWidth,
              borderColor: circle.borderColor,
            ),
            size: Size.square(circleIconExtent(circle)),
            zIndex: zIndex - layerZIndex,
            // A circle is not a marker: taps on it belong to the layer's hit notifier and to `MapOptions.onTap`,
            // resolved in Dart like the ones on a metre circle.
            tappable: false,
          ),
        );
      }
    }
    host.registry.setCircles(layerId, [
      for (final (circle, id, zIndex) in shapes) toPlatformCircle(circle, id, zIndex),
    ]);
    _publisher.publish(host, markers);
    registerHitTester(
      this,
      widget.hitNotifier,
      (camera, point) => [for (final circle in hitCircles(camera, widget.circles, point)) circle.hitValue],
    );
  }

  @override
  void dispose() {
    _publisher.dispose();
    super.dispose();
  }
}
