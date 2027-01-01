import 'package:flutter/widgets.dart';

import 'letter_print.dart';
import 'lettering.dart';
import 'osml_theme.dart';
import 'text_scale_cap.dart';
import 'tokens.dart';

/// Where the second print of a [Display] stands beside its usual place. In a
/// title that moves it takes these places in turn.
enum TitleSlip {
  none(Offset.zero),
  right(Offset(1, 0)),
  rightAndDown(Offset(1, 1)),
  down(Offset(0, 1));

  const TitleSlip(this._offset);

  /// The one at [time], each being held for [hold].
  factory TitleSlip.at(Duration time) =>
      values[time.inMicroseconds ~/ hold.inMicroseconds % values.length];

  static const hold = Duration(milliseconds: 500);

  final Offset _offset;
}

/// The title of a page, a dialog or a section, printed in capitals.
///
/// The letters are drawn at the horizontal scale of [step], and the title is
/// laid out at that width: it takes, wraps at and is cut by the width that
/// shows. One line is as high as a line of [step]; each further one stands 1.1
/// of the type size below the one before. The steps above [OsmlType.heading]
/// are printed a second time, in the second ink and a little out of register.
/// The title does not move by itself: its host hands it one [slip] after the
/// other where the second print slips.
/// What reaches past the box, such as the second print, is never clipped, also
/// not in a title that is cut.
///
/// A screen reader reads the whole [text] as it is written, as a heading.
class Display extends StatelessWidget {
  const Display(
    this.text, {
    super.key,
    required this.step,
    this.textAlign = TextAlign.start,
    this.maxLines,
    this.error = false,
    this.slip = TitleSlip.none,
  });

  final String text;
  final OsmlType step;

  /// Where the lines of a title that wraps stand in its box.
  final TextAlign textAlign;

  /// A longer title is cut at a word and ends in '…' on the last of these
  /// lines; null for no limit.
  final int? maxLines;

  /// Whether the title says that something failed: its letters are in the
  /// error colour.
  final bool error;

  final TitleSlip slip;

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    header: true,
    label: text,
    excludeSemantics: true,
    child: OsmlTextScaleCap(
      child: Lettering(
        text.toUpperCase(),
        step: step,
        ink: context.osml.color(error ? .error : .text),
        print: _print,
        slip: slip._offset,
        textAlign: textAlign,
        maxLines: maxLines,
      ),
    ),
  );

  LetterPrint get _print => switch (step) {
    .label ||
    .detail ||
    .body ||
    .title ||
    .headingCompact ||
    .heading => .worn,
    .displaySmall ||
    .displayEmptyCompact ||
    .displayCompact ||
    .displayChoiceList => .twice,
    .display ||
    .displaySignIn ||
    .displayConnect ||
    .displaySignInCard ||
    .displayEmpty => .twiceWide,
    .displayLarge || .displayPlayer => error ? .twiceWide : .twiceSlipped,
  };
}
