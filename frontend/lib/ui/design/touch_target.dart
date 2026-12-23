import 'package:flutter/widgets.dart';

/// The room a finger needs to hit [child]: as large as [child], and at least 48
/// pixels wide and [minHeight] high where the parent leaves the room. A smaller
/// [child] stands in its middle at its own size: it gets the constraints of the
/// parent unchanged.
class TouchTarget extends StatelessWidget {
  const TouchTarget({
    super.key,
    this.minHeight = defaultHeight,
    required this.child,
  });

  static const defaultHeight = 48.0;

  final double minHeight;

  final Widget child;

  @override
  Widget build(BuildContext context) => Stack(
    alignment: Alignment.center,
    fit: StackFit.passthrough,
    children: [
      SizedBox(width: 48, height: minHeight),
      child,
    ],
  );
}
