import 'package:flutter/widgets.dart';

/// Has [child] painted in a layer of its own, so that a change in it paints
/// nothing beside it again. It needs a place of a fixed size.
///
/// A part that is built again is laid out with all of the nearest
/// [LayoutBuilder] above it, and that is painted again; so there is one here.
class PaintedApart extends StatelessWidget {
  const PaintedApart({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) =>
      RepaintBoundary(child: LayoutBuilder(builder: (_, _) => child));
}
