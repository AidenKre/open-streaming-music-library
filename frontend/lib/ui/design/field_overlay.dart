import 'package:flutter/widgets.dart';

import 'overlay_child_place.dart';

/// Shows what [builder] makes over the whole window for as long as this is in
/// the tree, and builds it anew when this moves.
///
/// It belongs to a field: a press on it does not take the focus from there, and
/// is inside of every [TapRegion] of [region]. The Tab key passes it by.
class FieldOverlay extends StatefulWidget {
  const FieldOverlay({super.key, required this.region, required this.builder});

  /// The group of the field's own [TapRegion].
  final Object region;

  /// Gets where this stands in the window.
  final Widget Function(BuildContext context, Rect place) builder;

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
        child: ExcludeFocus(child: widget.builder(context, layout.childRect)),
      ),
    ),
    child: const SizedBox.expand(),
  );
}
