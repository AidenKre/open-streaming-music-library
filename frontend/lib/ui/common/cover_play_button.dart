import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/box.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/pressable.dart';
import 'package:frontend/ui/design/pressed_ground.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/slab.dart';

/// Plays or pauses what a cover stands for: a square chip of paper, 44 pixels
/// wide and high, that lies on the cover.
///
/// A disabled one is a faint frame with a muted sign. A screen reader finds a
/// button named [label].
class CoverPlayButton extends StatelessWidget {
  const CoverPlayButton({
    super.key,
    required this.sign,
    required this.label,
    required this.enabled,
    required this.onTap,
  });

  final OsmlSign sign;

  /// Says what it plays or pauses: 'Play White Room'.
  final String label;

  final bool enabled;
  final VoidCallback onTap;

  static const size = 44.0;

  /// Of the chip and of the ground around it, which tells it from the cover.
  static const _edge = 1.0;
  static const _seed = 6;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: size,
    child: Pressable(
      enabled: enabled,
      onTap: onTap,
      builder: (context, states) => Semantics(
        button: true,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Positioned.fill(
              left: -_edge,
              top: -_edge,
              right: -_edge,
              bottom: -_edge,
              child: ColoredBox(
                color: context.osml.color(.background).withValues(alpha: 0.78),
              ),
            ),
            Positioned.fill(
              left: _edge,
              top: _edge,
              right: _edge,
              bottom: _edge,
              child: _onGround(
                PressedGround(
                  isPressed: states.contains(WidgetState.pressed),
                  child: Center(
                    child: Sign(
                      sign,
                      label: label,
                      ink: enabled ? .textInverse : .textMuted,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );

  Widget _onGround(Widget sign) => enabled
      ? Slab(ink: .plain, isFaint: true, seed: _seed, child: sign)
      : Box(color: .border, seed: _seed, child: sign);
}
