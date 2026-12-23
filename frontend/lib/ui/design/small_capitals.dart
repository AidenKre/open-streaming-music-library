import 'package:flutter/widgets.dart';

import 'osml_theme.dart';
import 'tokens.dart';

/// A heading in small spaced capitals in [ink]. A screen reader reads [words]
/// as they are written, as a heading.
class SmallCapitals extends StatelessWidget {
  const SmallCapitals(
    this.words, {
    super.key,
    required this.ink,
    required this.left,
  }) : assert(
         left >= _letterSpacing / 2,
         'The first letter has room before it.',
       );

  final String words;
  final OsmlColor ink;

  /// The room before the first letter.
  final double left;

  static const _letterSpacing = 1.4;

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    header: true,
    label: words,
    excludeSemantics: true,
    child: Padding(
      // Half of the spacing stands before the first letter.
      padding: EdgeInsets.only(left: left - _letterSpacing / 2),
      child: Text(
        words.toUpperCase(),
        style: context.osml
            .type(.detail)
            .copyWith(
              color: context.osml.color(ink),
              fontWeight: FontWeight.w600,
              letterSpacing: _letterSpacing,
            ),
      ),
    ),
  );
}
