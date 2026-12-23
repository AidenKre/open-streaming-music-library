import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'ink_marks.dart';
import 'noise.dart';
import 'osml_theme.dart';
import 'pressable.dart';
import 'pressed_ground.dart';
import 'sign.dart';
import 'text_scale_cap.dart';
import 'tokens.dart';

enum RoundButtonSize {
  /// In a player bar: a ring with a radius of 14 pixels.
  small,

  /// On the compact player: a ring with a radius of 18 pixels.
  regular,

  /// On the wide player, and beside a name: a ring with a radius of 20 pixels.
  large,
}

/// A sign in a thin typed ring, for what is known by its sign: the controls of
/// the player.
///
/// The ring and the sign are printed twice. [OsmlSign.play] and
/// [OsmlSign.pause], the main ones of the controls, have a larger sign and a
/// ring in [OsmlColor.text] that is a pixel larger. The ring grows with the
/// text, as the sign does.
///
/// Pressed, disabled and busy it looks and is spoken as a framed `Button`, and
/// [OsmlSign.pending] stands in the place of the sign while it is busy. A
/// disabled one is printed once.
class RoundButton extends StatelessWidget {
  const RoundButton({
    super.key,
    required this.sign,
    required this.label,
    this.size = RoundButtonSize.regular,
    this.isOn,
    this.enabled = true,
    this.isBusy = false,
    required this.onTap,
  }) : assert(label != '', 'A round button needs a spoken label.');

  final OsmlSign sign;

  /// What a screen reader says: 'Next track'. It is not drawn.
  final String label;
  final RoundButtonSize size;

  /// Whether what it turns on is on, such as shuffle: then its sign and its
  /// ring are in the first ink. A screen reader says which. Null for a button
  /// that turns nothing on.
  final bool? isOn;

  /// Whether it can be pressed. One that cannot takes no press and no focus.
  final bool enabled;

  /// Whether what it started still goes on. Until then it takes no press and no
  /// focus.
  final bool isBusy;

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => OsmlTextScaleCap(
    child: Pressable(
      enabled: enabled && !isBusy,
      onTap: onTap,
      builder: (context, states) => Semantics(
        button: true,
        toggled: isOn,
        child: PressedGround(
          isPressed: states.contains(WidgetState.pressed),
          shape: BoxShape.circle,
          child: _signInRing(context),
        ),
      ),
    ),
  );

  Widget _signInRing(BuildContext context) {
    final osml = context.osml;
    final isMain = sign == .play || sign == .pause;
    final scale = MediaQuery.textScalerOf(context).scale(1);
    final (
      double ringRadius,
      SignSize otherSign,
      SignSize mainSign,
    ) = switch (size) {
      .small => (14, .mini, .small),
      .regular => (18, .small, .large),
      .large => (20, .regular, .extraLarge),
    };
    final radius = (isMain ? ringRadius + 1 : ringRadius) * scale;

    final (OsmlColor signInk, Color ringInk) = switch (isOn ?? false) {
      _ when !enabled => (.textMuted, osml.color(.border)),
      true => (.firstInk, osml.color(.firstInk)),
      false when isMain => (.text, osml.color(.text).withValues(alpha: 0.8)),
      false => (.text, osml.color(.borderStrong)),
    };
    return CustomPaint(
      painter: _RingPainter(
        ink: ringInk,
        secondInk: enabled ? osml.color(.firstInkPlate) : null,
        radius: radius,
        scale: scale,
        seed: sign.index,
      ),
      child: SizedBox.square(
        dimension: 2 * radius,
        child: Center(
          child: Sign(
            isBusy ? .pending : sign,
            label: label,
            size: isMain ? mainSign : otherSign,
            ink: signInk,
            isPrintedTwice: enabled,
          ),
        ),
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  const _RingPainter({
    required this.ink,
    required this.secondInk,
    required this.radius,
    required this.scale,
    required this.seed,
  });

  final Color ink;

  /// The ink of the print under the first; null for none.
  final Color? secondInk;
  final double radius;

  /// How large the marks are, 1 at the text scale 1.
  final double scale;
  final int seed;

  @override
  void paint(Canvas canvas, Size size) {
    final middle = size.center(Offset.zero);
    if (secondInk case final secondInk?) {
      _strikeRing(
        InkMarks.kept(canvas, weight: FontWeight.w700),
        '-~=:-',
        middle + const Offset(1.4, 1.05) * scale,
        ink: secondInk,
        seed: seed + 7,
      );
    }
    _strikeRing(
      InkMarks.kept(canvas, weight: FontWeight.w600),
      "-=:+~-=*'",
      middle,
      ink: ink,
      seed: seed,
    );
  }

  void _strikeRing(
    InkMarks marks,
    String characters,
    Offset middle, {
    required Color ink,
    required int seed,
  }) {
    final count = (2 * math.pi * radius / (3.7 * scale)).round();
    for (var i = 0; i < count; i++) {
      marks.strike(
        pickCharacter(characters, noiseAt(i, seed, 91)),
        middle + Offset.fromDirection(2 * math.pi * i / count, radius),
        6.4 * scale,
        ink,
      );
    }
    marks.dispose();
  }

  @override
  bool shouldRepaint(_RingPainter old) =>
      ink != old.ink ||
      secondInk != old.secondInk ||
      radius != old.radius ||
      scale != old.scale ||
      seed != old.seed;
}
