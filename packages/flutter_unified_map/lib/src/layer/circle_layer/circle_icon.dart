import 'package:flutter/widgets.dart';

import 'circle_marker.dart';

/// Side of the square icon [CircleIcon] needs for [circle]: the disc plus the outer half of its border, which is
/// how far flutter_map's `CirclePainter` reaches.
double circleIconExtent(CircleMarker circle) => 2 * circle.radius + circle.borderStrokeWidth;

/// What a pixel-radius [circle] looks like: circles sharing it share one rasterised icon.
Object circleIconKey(CircleMarker circle) =>
    ('circle', circle.radius, circle.color, circle.borderStrokeWidth, circle.borderColor);

/// A [CircleMarker] with a pixel radius, painted as flutter_map's `CirclePainter` paints it: the border stroked on
/// the disc's edge, then the disc over the stroke's inner half.
class CircleIcon extends StatelessWidget {
  final double radius;
  final Color color;
  final double borderStrokeWidth;
  final Color borderColor;

  const CircleIcon({
    super.key,
    required this.radius,
    required this.color,
    required this.borderStrokeWidth,
    required this.borderColor,
  });

  @override
  Widget build(BuildContext context) => CustomPaint(
    painter: _CircleIconPainter(
      radius: radius,
      color: color,
      borderStrokeWidth: borderStrokeWidth,
      borderColor: borderColor,
    ),
  );
}

class _CircleIconPainter extends CustomPainter {
  final double radius;
  final Color color;
  final double borderStrokeWidth;
  final Color borderColor;

  const _CircleIconPainter({
    required this.radius,
    required this.color,
    required this.borderStrokeWidth,
    required this.borderColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    if (borderStrokeWidth > 0) {
      canvas.drawCircle(
        center,
        radius,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = borderStrokeWidth
          ..color = borderColor,
      );
    }
    canvas.drawCircle(center, radius, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_CircleIconPainter oldDelegate) =>
      oldDelegate.radius != radius ||
      oldDelegate.color != color ||
      oldDelegate.borderStrokeWidth != borderStrokeWidth ||
      oldDelegate.borderColor != borderColor;
}
