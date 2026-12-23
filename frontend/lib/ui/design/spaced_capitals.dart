import 'package:flutter/widgets.dart';

import 'osml_theme.dart';
import 'tokens.dart';

/// A small line in spaced capitals: a plain heading, 'TRACKS  ·  11'. A dot
/// between two of its parts has twice the usual room.
///
/// Its first letter begins at the left edge of its box. A screen reader reads
/// [text] as it is written.
class SpacedCapitals extends StatelessWidget {
  const SpacedCapitals(this.text, {super.key, required this.ink});

  final String text;
  final OsmlColor ink;

  static const _letterSpacing = 1.4;

  @override
  Widget build(BuildContext context) => Transform.translate(
    // Half of the spacing stands before the first letter.
    offset: const Offset(-_letterSpacing / 2, 0),
    child: Text(
      text.toUpperCase().replaceAll(' · ', '  ·  '),
      semanticsLabel: text,
      style: context.osml
          .type(.detail)
          .copyWith(
            color: context.osml.color(ink),
            fontWeight: FontWeight.w600,
            letterSpacing: _letterSpacing,
          ),
    ),
  );
}
