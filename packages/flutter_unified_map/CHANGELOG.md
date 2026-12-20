## 1.2.0

- Adds `Marker.tappable`, selective camera rebuilds (`maybeRotationOf`/`maybeZoomOf`) and avoids full-map layout on camera moves.
- Captures most marker icons once, prioritises rendering and extends the plugin API with placeholders and priorities.
- Supports flutter_map 8.4 with snap wheel zoom and keeps its attribution exports for compatibility.
- Breaking: `Marker` implementors must add `tappable`; apps must import `package:material_ui/material_ui.dart`. The planned 1.2.0 number is kept.

## 1.1.0

- A `CircleMarker` with a pixel radius is drawn as a rasterised disc marker, as its documentation already said, instead of a native circle whose metre radius ballooned during a pinch; it is not tappable natively and draws in the marker plane.
- Strokes come out the same width on both native maps: Apple's dash pattern is compensated for the per-dash line cap, polygons carry their `cap`, `join` and `dashPattern` to both backends, Apple pins `miterLimit` to Flutter's 4, and `Polyline.useStrokeWidthInMeter` is implemented everywhere instead of being accepted and ignored.
- Marker icons are captured only once their widget has settled: `WidgetRasterizer.render` returns a `RasterizedWidget` saying so instead of the bytes alone, rasterises at most 4 widgets at a time, and `IconCache` renders an unsettled icon again on the next publish rather than keeping a wrong bitmap for the life of the map.

## 1.0.0

- Initial release.
- Aligned with flutter_map 8 before publishing: `MapEventSource.onDrag` / `onMultiFinger` (were `drag` /
  `multiFinger`; `doubleTap`, `flingAnimation`, `custom` and the fling events, never emitted, are gone); moves made
  with `MapController.move(id:)` carry `MapEventSource.mapController` and the id; `MapCamera.rotation` stays
  continuous instead of wrapping to [0, 360); `TileLayer.maxNativeZoom` (default 19, tiles scaled up above it),
  `maxZoom` (hides the layer above it, default infinity) and `tileDimension` (was `tileSize`); `StrokePattern`
  exposes `segments`, `spacingFactor` and `patternFit` as flutter_map; the polyline hit tolerance is
  `max(strokeWidth / 2 + borderStrokeWidth / 2, minimumHitbox)`; `CameraFit.maxZoom` no longer overrides
  `MapOptions.maxZoom`.
- Layers stack in the order of `UnifiedMap.children`, not in mount order.
- A `Marker` without `onTap` lets taps through to the map (`MarkerSpec.tappable`).
- Marker icons follow theme, text-scale and brightness changes; an icon is captured once unless it is still loading.
- Object ids no longer collide for distinct keys (`ValueKey(1)` vs `ValueKey('1')`, objects without `toString`).
- Failed shape and tile updates are reported and re-sent like marker updates; failures of camera moves, option
  updates and snapshots are reported instead of escaping as uncaught errors.
- Removed: `MapLayerWidget` (layers are recognised by their `MapLayerState`), the exported `toPlatform…`
  converters, `IconCache.peek` (now `lookup`). `RichAttributionWidget.showFlutterMapAttribution` is now
  `showUnifiedMapAttribution`.
