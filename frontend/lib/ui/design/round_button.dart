import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'ink_marks.dart';
import 'osml_theme.dart';
import 'pressable.dart';
import 'pressed_ground.dart';
import 'sign.dart';
import 'text_scale_cap.dart';
import 'tokens.dart';

// The measures here are from the approved drawing: see tokens.dart.

/// A ring below this radius has fine marks.
const _regularRadius = 14.0;

enum RoundButtonSize {
  /// In the mini player.
  miniPlayer(
    ringRadius: 13,
    sign: SignSize.miniPlayer,
    mainSign: SignSize.miniPlayerMain,
  ),

  /// In the player bar of a wide frame.
  small(ringRadius: 14, sign: SignSize.mini, mainSign: SignSize.small),

  /// On the compact player, and for the play buttons of an artist in a list.
  regular(ringRadius: 18, sign: SignSize.small, mainSign: SignSize.large),

  /// On the wide player, and beside a name.
  large(ringRadius: 20, sign: SignSize.regular, mainSign: SignSize.extraLarge);

  const RoundButtonSize({
    required double ringRadius,
    required SignSize sign,
    required SignSize mainSign,
  }) : _ringRadius = ringRadius,
       _sign = sign,
       _mainSign = mainSign;

  final double _ringRadius;
  final SignSize _sign;

  /// The size of the main signs, [OsmlSign.play] and [OsmlSign.pause].
  final SignSize _mainSign;
}

/// A sign in a thin typed ring, for what is known by its sign: the controls of
/// the player, and Play and Shuffle of an artist in a list.
///
/// The ring and the sign are printed twice. [OsmlSign.play] and
/// [OsmlSign.pause], the main ones, have a larger sign and a ring in
/// [OsmlColor.text] that is a pixel larger. The ring grows with the text, as
/// the sign does, up to [largestRingScale].
///
/// [OsmlSign.speaker] is no larger in a [RoundButtonSize.large] button than in
/// a regular one, and its ring has the fine marks of a small one.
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
    this.isOpen,
    this.enabled = true,
    this.isBusy = false,
    this.largestRingScale = double.infinity,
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

  /// Whether what it opens is open, such as a slider: then it is drawn as one
  /// that is on. A screen reader says which. Null for a button that opens
  /// nothing.
  final bool? isOpen;

  /// Whether it can be pressed. One that cannot takes no press and no focus.
  final bool enabled;

  /// Whether what it started still goes on. Until then it takes no press and no
  /// focus.
  final bool isBusy;

  /// How many times its plain size the ring has at most, for a place where it
  /// has no room to grow as far as the sign.
  final double largestRingScale;

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => OsmlTextScaleCap(
    child: Pressable(
      enabled: enabled && !isBusy,
      onTap: onTap,
      builder: (context, states) => Semantics(
        button: true,
        toggled: isOn,
        expanded: isOpen,
        // No larger than the ring, also where the room for it is.
        child: Center(
          widthFactor: 1,
          heightFactor: 1,
          child: PressedGround(
            isPressed: states.contains(WidgetState.pressed),
            shape: BoxShape.circle,
            child: _signInRing(context),
          ),
        ),
      ),
    ),
  );

  Widget _signInRing(BuildContext context) {
    final osml = context.osml;
    final isMain = sign == .play || sign == .pause;
    final scale = math.min(textScaleOf(context), largestRingScale);
    final radius = (size._ringRadius + (isMain ? 1 : 0)) * scale;

    final (OsmlColor signInk, Color ringInk) = switch (isOn ??
        isOpen ??
        false) {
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
        hasFineMarks: sign == .speaker || radius < _regularRadius * scale,
        scale: scale,
        seed: sign.index,
      ),
      child: SizedBox.square(
        dimension: 2 * radius,
        child: Center(
          child: Sign(
            isBusy ? .pending : sign,
            label: label,
            size: switch (sign) {
              _ when isMain => size._mainSign,
              .speaker when size == .large => RoundButtonSize.regular._sign,
              _ => size._sign,
            },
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
    required this.hasFineMarks,
    required this.scale,
    required this.seed,
  });

  final Color ink;

  /// The ink of the print under the first; null for none.
  final Color? secondInk;
  final double radius;

  /// Whether the marks are smaller and closer together.
  final bool hasFineMarks;

  /// How large the marks are, 1 at the text scale 1.
  final double scale;
  final int seed;

  /// Where the second print lies, from the first.
  static const _secondPrintShift = Offset(1.4, 1.05);

  @override
  void paint(Canvas canvas, Size size) {
    final middle = size.center(Offset.zero);
    if (secondInk case final secondInk?) {
      _strikeRing(
        InkMarks.kept(canvas, weight: FontWeight.w700),
        '-~=:-',
        middle + _secondPrintShift * scale,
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
    final (gap, size) = hasFineMarks ? (3.3, 5.6) : (3.7, 6.4);
    marks
      ..strikeRing(
        characters,
        middle,
        radius: radius,
        gap: gap * scale,
        size: size * scale,
        ink: ink,
        seed: seed,
      )
      ..dispose();
  }

  @override
  bool shouldRepaint(_RingPainter old) =>
      ink != old.ink ||
      secondInk != old.secondInk ||
      radius != old.radius ||
      hasFineMarks != old.hasFineMarks ||
      scale != old.scale ||
      seed != old.seed;
}
