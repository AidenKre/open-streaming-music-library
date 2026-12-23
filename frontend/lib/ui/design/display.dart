import 'package:flutter/widgets.dart';

import 'letter_print.dart';
import 'lettering.dart';
import 'osml_theme.dart';
import 'text_scale_cap.dart';
import 'tokens.dart';

/// The title of a page, a dialog or a section, printed in capitals.
///
/// The letters are drawn at the horizontal scale of [step], and the title is
/// laid out at that width: it takes, wraps at and is cut by the width that
/// shows. One line is as high as a line of [step]; each further one stands 1.1
/// of the type size below the one before. The steps above [OsmlType.heading]
/// are printed a second time, in the second ink and a little out of register.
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
  });

  final String text;
  final OsmlType step;

  /// Where the lines of a title that wraps stand in its box.
  final TextAlign textAlign;

  /// A longer title ends in '…' on the last of these lines; null for no limit.
  final int? maxLines;

  /// Whether the title says that something failed: its letters are in the
  /// error colour.
  final bool error;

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
    .displaySmall || .displayCompact => .twice,
    .display => .twiceWide,
    .displayLarge || .displayPlayer => error ? .twiceWide : .twiceSlipped,
  };
}
