import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/box.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/pressable.dart';
import 'package:frontend/ui/design/pressed_ground.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/slab.dart';

/// A button that lies on a cover, such as the one that plays or pauses what the
/// cover stands for: a square chip of paper with a sign, 44 pixels wide and
/// high.
///
/// A disabled one is a faint frame with a muted sign. A screen reader finds a
/// button named [label].
class CoverChip extends StatelessWidget {
  const CoverChip({
    super.key,
    required this.sign,
    required this.label,
    this.enabled = true,
    this.isFaint = true,
    required this.onTap,
  });

  final OsmlSign sign;

  /// Says what it does: 'Play White Room'.
  final String label;

  final bool enabled;

  /// Whether it is one of many, which stand back a little: see [Slab.isFaint].
  final bool isFaint;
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
      ? Slab(ink: .plain, isFaint: isFaint, seed: _seed, child: sign)
      : Box(color: .border, seed: _seed, child: sign);
}
