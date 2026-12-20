import 'package:flutter/widgets.dart';

import 'camera/map_camera.dart';
import 'controller/map_controller.dart';
import 'options/map_options.dart';

enum UnifiedMapAspect { camera, controller, options, rotation, zoom }

/// Exposes the live camera, controller and options to descendants of a `UnifiedMap`, by aspect so that a
/// widget reading only the controller does not rebuild on every camera change, and one reading only the
/// rotation (a compass button) does not rebuild on every pan either.
class UnifiedMapInheritedModel extends InheritedModel<UnifiedMapAspect> {
  final MapCamera camera;
  final MapController controller;
  final MapOptions options;

  const UnifiedMapInheritedModel({
    super.key,
    required this.camera,
    required this.controller,
    required this.options,
    required super.child,
  });

  static MapCamera? maybeCameraOf(BuildContext context) =>
      InheritedModel.inheritFrom<UnifiedMapInheritedModel>(context, aspect: UnifiedMapAspect.camera)?.camera;

  static MapController? maybeControllerOf(BuildContext context) =>
      InheritedModel.inheritFrom<UnifiedMapInheritedModel>(context, aspect: UnifiedMapAspect.controller)?.controller;

  static MapOptions? maybeOptionsOf(BuildContext context) =>
      InheritedModel.inheritFrom<UnifiedMapInheritedModel>(context, aspect: UnifiedMapAspect.options)?.options;

  /// The camera's rotation; dependents rebuild only when it changes, not on every pan.
  static double? maybeRotationOf(BuildContext context) =>
      InheritedModel.inheritFrom<UnifiedMapInheritedModel>(context, aspect: UnifiedMapAspect.rotation)?.camera.rotation;

  /// The camera's zoom; dependents rebuild only when it changes, not on every pan.
  static double? maybeZoomOf(BuildContext context) =>
      InheritedModel.inheritFrom<UnifiedMapInheritedModel>(context, aspect: UnifiedMapAspect.zoom)?.camera.zoom;

  @override
  bool updateShouldNotify(UnifiedMapInheritedModel oldWidget) =>
      camera != oldWidget.camera || controller != oldWidget.controller || options != oldWidget.options;

  @override
  bool updateShouldNotifyDependent(UnifiedMapInheritedModel oldWidget, Set<UnifiedMapAspect> dependencies) =>
      (dependencies.contains(UnifiedMapAspect.camera) && camera != oldWidget.camera) ||
      (dependencies.contains(UnifiedMapAspect.controller) && controller != oldWidget.controller) ||
      (dependencies.contains(UnifiedMapAspect.options) && options != oldWidget.options) ||
      (dependencies.contains(UnifiedMapAspect.rotation) && camera.rotation != oldWidget.camera.rotation) ||
      (dependencies.contains(UnifiedMapAspect.zoom) && camera.zoom != oldWidget.camera.zoom);
}
