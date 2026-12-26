import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/pressable.dart';
import 'package:frontend/ui/design/pressed_ground.dart';

/// What a player shows of its track, as the button that opens the full player.
class PlayerTrackPress extends StatelessWidget {
  const PlayerTrackPress({
    super.key,
    required this.onOpenPlayer,
    this.ringOutside = 0,
    required this.child,
  });

  final VoidCallback onOpenPlayer;

  /// How far outside [child] the focus ring is drawn.
  final double ringOutside;
  final Widget child;

  @override
  Widget build(BuildContext context) => Pressable(
    onTap: onOpenPlayer,
    ringOutside: ringOutside,
    builder: (_, states) => Semantics(
      button: true,
      child: PressedGround(
        isPressed: states.contains(WidgetState.pressed),
        child: child,
      ),
    ),
  );
}
