import 'package:flutter/widgets.dart';

import 'box.dart';
import 'pressable.dart';
import 'pressed_ground.dart';
import 'sign.dart';
import 'tokens.dart';

// The measures here are from the approved drawing: see tokens.dart.

/// The x that takes a notice away: a small [OsmlSign.close] in
/// [OsmlColor.textMuted], in the middle of a frame in [OsmlColor.border].
class DismissButton extends StatelessWidget {
  const DismissButton({super.key, required this.label, required this.onTap})
    : assert(label != '', 'A dismiss button needs a spoken label.');

  /// How large the frame around the x is.
  static const frameSize = Size.square(24);

  /// How large the part is that takes the press, with the frame in its middle.
  static const targetSize = Size.square(48);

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
      child: SizedBox.fromSize(
        size: targetSize,
        child: Center(
          child: Box(
            color: .border,
            seed: 91,
            child: PressedGround(
              isPressed: states.contains(WidgetState.pressed),
              child: SizedBox.fromSize(
                size: frameSize,
                child: Center(
                  child: Sign(
                    .close,
                    label: label,
                    size: .extraSmall,
                    ink: .textMuted,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}
