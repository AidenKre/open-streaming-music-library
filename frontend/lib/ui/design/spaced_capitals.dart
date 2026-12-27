import 'package:flutter/widgets.dart';

import 'osml_theme.dart';
import 'text_scale_cap.dart';
import 'tokens.dart';

// The measures here are from the approved drawing: see tokens.dart.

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

  /// The room between two letters, at the text scale 1.
  static const _spacing = 1.4;

  /// How such capitals are typed in a line that has no box of its own for them,
  /// such as on a slab. The room between their letters stays as it is where the
  /// text is larger.
  static TextStyle styleOf(OsmlTokens osml) => osml
      .type(.detail)
      .copyWith(fontWeight: FontWeight.w600, letterSpacing: _spacing);

  @override
  Widget build(BuildContext context) {
    final spacing = _spacing * textScaleOf(context);
    final capitals = text.toUpperCase();
    return Transform.translate(
      // Half of the spacing stands before the first letter.
      offset: Offset(-spacing / 2, 0),
      child: Text(
        isTight ? capitals : capitals.replaceAll(' · ', '  ·  '),
        semanticsLabel: text,
        style: styleOf(
          context.osml,
        ).copyWith(color: context.osml.color(ink), letterSpacing: spacing),
      ),
    );
  }
}
