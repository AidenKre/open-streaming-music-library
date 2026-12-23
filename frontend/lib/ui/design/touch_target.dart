import 'package:flutter/widgets.dart';

/// The room a finger needs to hit [child]: as large as [child], and at least 48
/// pixels on each side where the parent leaves the room. A smaller [child]
/// stands in its middle at its own size: it gets the constraints of the parent
/// unchanged.
class TouchTarget extends StatelessWidget {
  const TouchTarget({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Stack(
    alignment: Alignment.center,
    fit: StackFit.passthrough,
    children: [const SizedBox.square(dimension: 48), child],
  );
}
