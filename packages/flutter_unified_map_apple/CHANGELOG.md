## 1.2.0

- Honours marker opacity and keeps glides running when icons change during transitions.
- Caches unused marker icons up to 16 MB until memory pressure.

## 1.1.0

- `PPolyline.widthInMeters` is honoured: a ground-width line strokes in map points through `GroundWidthPolylineRenderer`, and a snapshot converts that width back to points at its zoom.
- Dash patterns come out the length they were given: Core Graphics puts the line cap on each dash, so every on length is shortened by the stroke width and every gap lengthened by it when the cap is not butt.
- Polygons and circles apply their `cap`, `join` and `dashPattern`, which were dropped, and `miterLimit` is pinned to Flutter's 4 instead of Core Graphics' 10, which turned a sharp corner into a spike.

## 1.0.0

- Initial release: `flutter_unified_map` on Apple MapKit for iOS 15+ and macOS 12+.
- Markers from rasterised icons, with anchor, rotation, flat markers, zIndex and native taps.
- Marker transitions (`PlatformMarkerTransition`): appear from / disappear to a position with a fade, glide on
  position changes, ease-in-out, driven frame by frame so they follow the camera.
- Polylines (borders, dash patterns, geodesic), polygons with holes, circles and URL tile layers in one zIndex order.
- Camera: Web Mercator zoom, padding with Google Maps semantics, animated moves, `fitBounds` with bearing, projections.
- Load and error events, snapshots composed with every layer.
