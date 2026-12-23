import 'package:flutter/widgets.dart';

import 'osml_theme.dart';
import 'tokens.dart';

/// Words in small spaced capitals in [ink], above what they name. A screen
/// reader reads [words] as they are written, as a heading.
class SmallCapitals extends StatelessWidget {
  const SmallCapitals(
    this.words, {
    super.key,
    required this.ink,
    required this.left,
  }) : assert(
         left >= _letterSpacing,
         'The first letter has room before it, also at a large text.',
       );

  final String words;
  final OsmlColor ink;

  /// The room before the first letter.
  final double left;

  static const _letterSpacing = 1.4;

  @override
  Widget build(BuildContext context) {
    final spacing = MediaQuery.textScalerOf(context).scale(_letterSpacing);
    return Semantics(
      container: true,
      header: true,
      label: words,
      excludeSemantics: true,
      child: Padding(
        // Half of the spacing stands before the first letter.
        padding: EdgeInsets.only(left: left - spacing / 2),
        child: Text(
          words.toUpperCase(),
          style: context.osml
              .type(.detail)
              .copyWith(
                color: context.osml.color(ink),
                fontWeight: FontWeight.w600,
                letterSpacing: spacing,
              ),
        ),
      ),
    );
  }
}
