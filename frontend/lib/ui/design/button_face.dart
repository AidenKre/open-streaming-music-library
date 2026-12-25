import 'package:flutter/widgets.dart';

import 'osml_theme.dart';
import 'shrinking_sides.dart';
import 'sign.dart';
import 'text_scale_cap.dart';
import 'tokens.dart';
import 'typed_width.dart';

// The measures here are from the approved drawing: see tokens.dart.

/// The room at each side of a sign that stands without a label.
const _sideOfSign = 10.0;

/// The room above a label and below it, which its lift moves.
const _aboveLabel = 6.0;

/// How the label and the signs of a button are set.
enum ButtonLettering {
  regular(
    step: .detail,
    letterSpacing: 1.4,
    weight: OsmlWeight.label,
    sign: SignSize.small,
    signAlone: SignSize.word,
    signGap: 9,
    side: 15,
  ),
  small(
    step: .detail,
    fontSize: .smallButton,
    letterSpacing: 0.54,
    weight: FontWeight(540),
    sign: SignSize.extraSmall,
    signAlone: SignSize.extraSmall,
    signGap: 8.5,
    side: 12,
    lift: 2,
    signsStandOut: true,
  ),
  smallOnWide(
    step: .detail,
    fontSize: .smallButtonOnWide,
    letterSpacing: 0.64,
    weight: FontWeight(540),
    sign: SignSize.extraSmall,
    signAlone: SignSize.extraSmall,
    signGap: 10,
    side: 12,
    lift: 1,
    signsStandOut: true,
  ),

  /// For a button that opens a menu.
  menu(
    step: .body,
    weight: OsmlWeight.medium,
    sign: SignSize.small,
    signAlone: SignSize.small,
    signGap: 9,
    side: 12,
    inCapitals: false,
  ),

  /// For a button without a ground.
  bare(
    step: .body,
    weight: OsmlWeight.medium,
    sign: SignSize.small,
    signAlone: SignSize.small,
    signGap: 9,
    side: 0,
    lift: 2,
    inCapitals: false,
  );

  const ButtonLettering({
    required OsmlType step,
    OsmlTypeSize? fontSize,
    double letterSpacing = 0,
    required FontWeight weight,
    required SignSize sign,
    required SignSize signAlone,
    required double signGap,
    required double side,
    double lift = 0,
    bool inCapitals = true,
    bool signsStandOut = false,
  }) : _step = step,
       _fontSize = fontSize,
       _letterSpacing = letterSpacing,
       _weight = weight,
       _sign = sign,
       _signAlone = signAlone,
       _signGap = signGap,
       _side = side,
       _lift = lift,
       _inCapitals = inCapitals,
       _signsStandOut = signsStandOut;

  final OsmlType _step;

  /// Null for that of the step.
  final OsmlTypeSize? _fontSize;
  final double _letterSpacing;
  final FontWeight _weight;
  final SignSize _sign;

  /// The size of a sign that stands without a label.
  final SignSize _signAlone;
  final double _signGap;

  /// The room at each side of the label.
  final double _side;

  /// How far the label and the signs stand above the middle.
  final double _lift;
  final bool _inCapitals;

  /// Whether signs are in the first ink beside a label in [OsmlColor.text].
  final bool _signsStandOut;

  /// How a label is typed, in the thick letters that a slab needs where it
  /// [isHeavy].
  TextStyle styleIn(OsmlTokens osml, {required bool isHeavy}) => osml
      .type(_step)
      .copyWith(
        fontSize: _fontSize == null ? null : osml.typeSize(_fontSize),
        letterSpacing: _letterSpacing,
        fontWeight: isHeavy ? OsmlWeight.onSlab : _weight,
      );
}

/// The label of a button with its signs, or its sign alone.
class ButtonFace extends StatelessWidget {
  const ButtonFace({
    super.key,
    required this.label,
    required this.showsLabel,
    required this.sign,
    required this.opensMenu,
    required this.isBusy,
    required this.isHeavy,
    required this.ink,
    required this.lettering,
  });

  final String label;

  /// Whether [label] is drawn. Where it is not, [sign] is set in its place, as
  /// thick as its letters and in [ink].
  final bool showsLabel;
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

  /// Whether [sign] leads to another page or closes one, and so is set like
  /// the letters.
  bool get _isLetter => _isLastLetter || sign == .back || sign == .closeDown;

  /// Whether [sign] points to the right, and so is set after the label.
  bool get _isLastLetter => sign == .forward || sign == .closeRight;

  /// How wide it is at [context] with its label in one line.
  double widthAt(BuildContext context) {
    final sign = this.sign;
    if (!showsLabel) return 2 * _sideOfSign + _draw(sign!).widthAt(context);
    final words = TextSpan(
      style: _styleIn(context.osml),
      children: [_wordsIn(context.osml)],
    );
    return 2 * lettering._side +
        (sign == null || _isLetter
            ? 0
            : _draw(sign).widthAt(context) + _signGapAt(context)) +
        typedWidth(context, words) +
        (opensMenu ? context.osml.space(.sm) + _menuSign.widthAt(context) : 0);
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(
      top: _aboveLabel - lettering._lift,
      bottom: _aboveLabel + lettering._lift,
    ),
    child: ShrinkingSides(
      widest: showsLabel ? lettering._side : _sideOfSign,
      fillsWidth: opensMenu,
      mark: isBusy && sign == null ? _draw(.pending) : null,
      child: switch (sign) {
        final sign? when !showsLabel => _signOrMark(sign),
        _ when opensMenu => _withMenuSign(context),
        _ => _withSign(context),
      },
    ),
  );

  Widget _withMenuSign(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    mainAxisAlignment: MainAxisAlignment.spaceBetween,
    spacing: context.osml.space(.sm),
    children: [
      Flexible(child: _withSign(context)),
      _menuSign,
    ],
  );

  Sign get _menuSign =>
      Sign(.down, label: label, size: lettering._sign, ink: _standOutInk);

  double _signGapAt(BuildContext context) =>
      lettering._signGap * textScaleOf(context);

  Widget _withSign(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    spacing: _signGapAt(context),
    children: [
      if (sign case final sign? when !_isLetter) _signOrMark(sign),
      Flexible(child: _words(context.osml)),
    ],
  );

  Widget _words(OsmlTokens osml) => Text.rich(
    _wordsIn(osml),
    textAlign: opensMenu ? TextAlign.start : TextAlign.center,
    textWidthBasis: TextWidthBasis.longestLine,
    style: _styleIn(osml),
  );

  TextStyle _styleIn(OsmlTokens osml) => lettering
      .styleIn(osml, isHeavy: isHeavy)
      .copyWith(color: osml.color(ink));

  /// The label, with [sign] in the same line where it is set like the letters.
  TextSpan _wordsIn(OsmlTokens osml) {
    final typed = sign?.characters;
    final letter = TextSpan(
      text: isBusy
          ? OsmlSign.pending.characters.padLeft(typed?.length ?? 0)
          : typed,
      style: TextStyle(color: osml.color(_signInk)),
    );
    const twoLetters = TextSpan(text: '  ');
    return TextSpan(
      children: [
        if (_isLetter && !_isLastLetter) ...[letter, twoLetters],
        TextSpan(text: lettering._inCapitals ? label.toUpperCase() : label),
        if (_isLastLetter) ...[twoLetters, letter],
      ],
    );
  }

  Sign _draw(OsmlSign sign) => showsLabel
      ? Sign(sign, label: label, size: lettering._sign, ink: _signInk)
      : Sign(
          sign,
          label: label,
          size: lettering._signAlone,
          weight: isHeavy ? .heavy : .regular,
          ink: ink,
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
}
