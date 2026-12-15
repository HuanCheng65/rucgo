import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Marks the root render object of a [SnapshotWidget]'s child subtree.
///
/// While [active] is true, [SnapshotWidget] rasterizes its child into a
/// detached offscreen [OffsetLayer] anchored at `(0, 0)` (independent of any
/// outer slide or scale transform). Descendant glass and progressive-blur
/// render objects resolve their backdrop-pass coordinates relative to this
/// surface rather than the root screen so the captured snapshot is never
/// displaced during push/pop/reveal transitions.
class GlassSnapshotSurface extends SingleChildRenderObjectWidget {
  /// Creates a [GlassSnapshotSurface] boundary around [child].
  const GlassSnapshotSurface({
    required this.active,
    required super.child,
    super.key,
  });

  /// Whether an enclosing [SnapshotWidget] is currently snapshotting this
  /// subtree.
  final bool active;

  @override
  RenderGlassSnapshotSurface createRenderObject(BuildContext context) =>
      RenderGlassSnapshotSurface(active: active);

  @override
  void updateRenderObject(
    BuildContext context,
    RenderGlassSnapshotSurface renderObject,
  ) {
    renderObject.active = active;
  }
}

/// Render object for [GlassSnapshotSurface].
class RenderGlassSnapshotSurface extends RenderProxyBox {
  /// Creates a render object tracking whether an enclosing [SnapshotWidget]
  /// is currently snapshotting this subtree.
  RenderGlassSnapshotSurface({required bool active}) : _active = active;

  bool _active;

  /// Whether snapshotting is currently active for this subtree.
  bool get active => _active;
  set active(bool value) {
    if (_active == value) return;
    _active = value;
    markNeedsPaint();
  }
}

/// Returns the nearest active [RenderGlassSnapshotSurface] above [node],
/// or null when painting directly into the live screen.
RenderGlassSnapshotSurface? enclosingSnapshotSurfaceOf(RenderObject node) {
  RenderObject? current = node.parent;
  while (current != null) {
    if (current is RenderGlassSnapshotSurface && current.active) {
      return current;
    }
    current = current.parent;
  }
  return null;
}
