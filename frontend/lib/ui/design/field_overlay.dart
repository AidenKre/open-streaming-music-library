import 'package:flutter/widgets.dart';

import 'overlay_child_place.dart';

/// Shows what [builder] makes over the whole window for as long as this is in
/// the tree and in sight, and builds it anew when this moves. It is out of
/// sight where a scroll view or another part around it cuts all of it off.
///
/// The [MediaQuery] in it has the keyboard and the safe areas of the window,
/// whatever of them is taken around this, and follows them.
///
/// It belongs to a field: a press on it does not take the focus from there, and
/// is inside of every [TapRegion] of [region]. The Tab key passes it by.
class FieldOverlay extends StatefulWidget {
  const FieldOverlay({super.key, required this.region, required this.builder});

  /// The group of the field's own [TapRegion].
  final Object region;

  /// Gets where this stands in the window, and the part of the window that what
  /// is around this lets it be seen in.
  final Widget Function(BuildContext context, Rect place, Rect sight) builder;

  @override
  State<FieldOverlay> createState() => _FieldOverlayState();
}

class _FieldOverlayState extends State<FieldOverlay> {
  final _portal = OverlayPortalController()..show();

  @override
  Widget build(BuildContext context) => OverlayPortal.overlayChildLayoutBuilder(
    controller: _portal,
    overlayLocation: .rootOverlay,
    overlayChildBuilder: (context, layout) => TextFieldTapRegion(
      child: TapRegion(
        groupId: widget.region,
        child: ExcludeFocus(child: _buildInSight(context, layout)),
      ),
    ),
    child: const SizedBox.expand(),
  );

  Widget _buildInSight(BuildContext context, OverlayChildLayoutInfo layout) {
    final sight = _sight;
    if (sight == null || !sight.overlaps(layout.childRect)) {
      return const SizedBox.shrink();
    }
    // The one that an [OverlayPortal] gives stays as it was when that is built,
    // and the keyboard can come up without a build of the field.
    return MediaQuery.fromView(
      view: View.of(context),
      child: Builder(
        builder: (context) => widget.builder(context, layout.childRect, sight),
      ),
    );
  }

  /// Null where nothing of this can be seen.
  Rect? get _sight {
    final window = Overlay.of(
      context,
      rootOverlay: true,
    ).context.findRenderObject()!;
    var sight = window.paintBounds;
    var part = context.findRenderObject()!;
    while (part != window) {
      final around = part.parent!;
      // A list keeps a field with the focus when it is far out of sight.
      if (!around.paintsChild(part)) return null;
      if (around.describeApproximatePaintClip(part) case final clip?) {
        final transform = around.getTransformTo(window);
        sight = sight.intersect(MatrixUtils.transformRect(transform, clip));
      }
      part = around;
    }
    return sight.isEmpty ? null : sight;
  }
}
