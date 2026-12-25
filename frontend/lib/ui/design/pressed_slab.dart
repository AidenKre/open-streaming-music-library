import 'package:flutter/widgets.dart';

import 'pressed_ground.dart';
import 'slab.dart';

/// The [Slab] under [child], which sinks towards its second print while it is
/// pressed, with [PressedGround] on it.
class PressedSlab extends StatelessWidget {
  const PressedSlab({
    super.key,
    required this.isPressed,
    required this.seed,
    required this.child,
  });

  final bool isPressed;

  /// The [Slab.seed].
  final int seed;

  final Widget child;

  @override
  Widget build(BuildContext context) => Transform.translate(
    offset: isPressed ? const Offset(2, 2) : Offset.zero,
    child: Slab(
      // The second print is nearer by as much as the slab sinks, so it stays
      // where it is.
      nearSecondPrint: isPressed,
      seed: seed,
      child: PressedGround(isPressed: isPressed, child: child),
    ),
  );
}
