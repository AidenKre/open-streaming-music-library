import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/pressable.dart';
import 'package:frontend/ui/design/pressed_ground.dart';

/// What a player shows of its track, as the button that opens the full player.
class PlayerTrackPress extends StatelessWidget {
  const PlayerTrackPress({
    super.key,
    required this.onOpenPlayer,
    required this.child,
  });

  final VoidCallback onOpenPlayer;
  final Widget child;

  @override
  Widget build(BuildContext context) => Pressable(
    onTap: onOpenPlayer,
    builder: (_, states) => Semantics(
      button: true,
      child: PressedGround(
        isPressed: states.contains(WidgetState.pressed),
        child: child,
      ),
    ),
  );
}
