import 'package:flutter/widgets.dart';

import 'osml_theme.dart';
import 'tokens.dart';

/// A small line in spaced capitals: a plain heading, 'TRACKS  ·  11'. A dot
/// between two of its parts has twice the usual room, unless [isTight].
///
/// Its first letter begins at the left edge of its box. A screen reader reads
/// [text] as it is written.
class SpacedCapitals extends StatelessWidget {
  const SpacedCapitals(
    this.text, {
    super.key,
    required this.ink,
    this.isTight = false,
  });

  final String text;
  final OsmlColor ink;
  final bool isTight;

  /// The room between two letters, which grows with the text.
  static double spacingIn(BuildContext context) =>
      MediaQuery.textScalerOf(context).scale(1.4);

  @override
  Widget build(BuildContext context) {
    final spacing = spacingIn(context);
    final capitals = text.toUpperCase();
    return Transform.translate(
      // Half of the spacing stands before the first letter.
      offset: Offset(-spacing / 2, 0),
      child: Text(
        isTight ? capitals : capitals.replaceAll(' · ', '  ·  '),
        semanticsLabel: text,
        style: context.osml
            .type(.detail)
            .copyWith(
              color: context.osml.color(ink),
              fontWeight: FontWeight.w600,
              letterSpacing: spacing,
            ),
      ),
    );
  }
}
