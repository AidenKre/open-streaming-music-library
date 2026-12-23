import 'package:flutter/widgets.dart';

import 'osml_theme.dart';
import 'shrinking_sides.dart';
import 'sign.dart';
import 'tokens.dart';

/// How the label and the signs of a button are set.
enum ButtonLettering {
  regular(
    fontSize: 12.66,
    letterSpacing: 1.4,
    weight: FontWeight(560),
    sign: SignSize.small,
    letterSign: SignSize.word,
    signGap: 9,
    twoLetters: 18.8,
    side: 15,
  ),
  small(
    fontSize: 11.2,
    letterSpacing: 0.54,
    weight: FontWeight(540),
    sign: SignSize.chip,
    letterSign: SignSize.chip,
    signGap: 8.5,
    twoLetters: 15.2,
    side: 12,
    signsStandOut: true,
  ),
  smallOnWide(
    fontSize: 12,
    letterSpacing: 0.64,
    weight: FontWeight(540),
    sign: SignSize.chip,
    letterSign: SignSize.chip,
    signGap: 10,
    twoLetters: 16.4,
    side: 12,
    signsStandOut: true,
  ),

  /// For a button that opens a menu.
  menu(
    fontSize: 14.24,
    weight: FontWeight(520),
    sign: SignSize.small,
    letterSign: SignSize.small,
    signGap: 9,
    twoLetters: 18,
    side: 12,
    inCapitals: false,
  ),

  /// For a button without a ground.
  bare(
    fontSize: 14.24,
    weight: FontWeight(520),
    sign: SignSize.small,
    letterSign: SignSize.small,
    signGap: 9,
    twoLetters: 18,
    side: 0,
    inCapitals: false,
  );

  const ButtonLettering({
    required double fontSize,
    double letterSpacing = 0,
    required FontWeight weight,
    required SignSize sign,
    required SignSize letterSign,
    required double signGap,
    required double twoLetters,
    required double side,
    bool inCapitals = true,
    bool signsStandOut = false,
  }) : _fontSize = fontSize,
       _letterSpacing = letterSpacing,
       _weight = weight,
       _sign = sign,
       _letterSign = letterSign,
       _signGap = signGap,
       _twoLetters = twoLetters,
       _side = side,
       _inCapitals = inCapitals,
       _signsStandOut = signsStandOut;

  final double _fontSize;
  final double _letterSpacing;
  final FontWeight _weight;
  final SignSize _sign;

  /// The size of a sign that is set like the letters.
  final SignSize _letterSign;
  final double _signGap;

  /// How far a sign that is set like the letters is from the label.
  final double _twoLetters;

  /// The room at each side of the label.
  final double _side;
  final bool _inCapitals;

  /// Whether signs are in the first ink beside a label in [OsmlColor.text].
  final bool _signsStandOut;
}

/// The label of a button with its signs, in a room at least 44 pixels high.
class ButtonFace extends StatelessWidget {
  const ButtonFace({
    super.key,
    required this.label,
    required this.sign,
    required this.opensMenu,
    required this.isBusy,
    required this.isHeavy,
    required this.ink,
    required this.lettering,
  });

  final String label;
  final OsmlSign? sign;

  /// Whether [OsmlSign.down] stands at the right end.
  final bool opensMenu;

  /// Whether [OsmlSign.pending] stands in the place of [sign], or before the
  /// label where there is none.
  final bool isBusy;

  /// Whether the label is in the thick letters that a slab needs.
  final bool isHeavy;
  final OsmlColor ink;
  final ButtonLettering lettering;

  OsmlColor get _standOutInk => ink == .text ? .firstInk : ink;

  OsmlColor get _signInk => lettering._signsStandOut ? _standOutInk : ink;

  /// Whether [sign] leads to another page, and so is set like the letters.
  bool get _isLetter => switch (sign) {
    .back || .closeDown || .forward => true,
    _ => false,
  };

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(minHeight: 44),
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: ShrinkingSides(
        widest: lettering._side,
        child: opensMenu ? _withMenuSign(context) : _withSign(context),
      ),
    ),
  );

  Widget _withMenuSign(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    mainAxisAlignment: MainAxisAlignment.spaceBetween,
    spacing: context.osml.space(.sm),
    children: [
      Flexible(child: _withSign(context)),
      Sign(.down, label: label, size: lettering._sign, ink: _standOutInk),
    ],
  );

  Widget _withSign(BuildContext context) {
    final words = _words(context.osml);
    final parts = [
      if (sign case final sign?) _signOrMark(sign),
      Flexible(child: isBusy && sign == null ? _markBefore(words) : words),
    ];
    return Row(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      spacing: MediaQuery.textScalerOf(
        context,
      ).scale(_isLetter ? lettering._twoLetters : lettering._signGap),
      children: sign == .forward ? parts.reversed.toList() : parts,
    );
  }

  Widget _words(OsmlTokens osml) => Text(
    lettering._inCapitals ? label.toUpperCase() : label,
    textAlign: opensMenu ? TextAlign.start : TextAlign.center,
    textWidthBasis: TextWidthBasis.longestLine,
    style: osml
        .type(.body)
        .copyWith(
          fontSize: lettering._fontSize,
          letterSpacing: lettering._letterSpacing,
          fontWeight: isHeavy ? const FontWeight(750) : lettering._weight,
          color: osml.color(ink),
        ),
  );

  Sign _draw(OsmlSign sign) => Sign(
    sign,
    label: label,
    size: _isLetter ? lettering._letterSign : lettering._sign,
    weight: _isLetter ? .regular : .heavy,
    ink: _signInk,
  );

  /// [sign], or the busy mark in the middle of the room that [sign] takes.
  Widget _signOrMark(OsmlSign sign) => isBusy
      ? Stack(
          alignment: Alignment.center,
          children: [
            Visibility.maintain(visible: false, child: _draw(sign)),
            _draw(.pending),
          ],
        )
      : _draw(sign);

  /// [words] with the busy mark before them, which takes no room.
  Widget _markBefore(Widget words) {
    // Without a side the mark stands as close as a letter would. The blank edge
    // of its cell is all that lies over the words.
    final (gap, shift) = lettering._side > 0 ? (3.0, -1.0) : (0.0, -0.94);
    return Stack(
      clipBehavior: Clip.none,
      children: [
        words,
        Positioned(
          left: 0,
          top: 0,
          bottom: 0,
          child: FractionalTranslation(
            translation: Offset(shift, 0),
            child: Padding(
              padding: EdgeInsets.only(right: gap),
              child: _draw(.pending),
            ),
          ),
        ),
      ],
    );
  }
}
