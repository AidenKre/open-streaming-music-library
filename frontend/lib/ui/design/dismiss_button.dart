import 'package:flutter/widgets.dart';

import 'box.dart';
import 'pressable.dart';
import 'pressed_ground.dart';
import 'sign.dart';
import 'tokens.dart';

/// The x that takes a notice away: a small [OsmlSign.close] in
/// [OsmlColor.textMuted], in the middle of a frame of 24 pixels in
/// [OsmlColor.border]. The target around it is 48 pixels wide and high.
class DismissButton extends StatelessWidget {
  const DismissButton({super.key, required this.label, required this.onTap})
    : assert(label != '', 'A dismiss button needs a spoken label.');

  /// What a screen reader says: 'Dismiss Offline'. It is not drawn.
  final String label;

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Pressable(
    onTap: onTap,
    builder: (_, states) => Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      child: Box(
        color: .border,
        seed: 91,
        child: PressedGround(
          isPressed: states.contains(WidgetState.pressed),
          child: SizedBox.square(
            dimension: 24,
            child: Center(
              child: Sign(.close, label: label, size: .chip, ink: .textMuted),
            ),
          ),
        ),
      ),
    ),
  );
}
