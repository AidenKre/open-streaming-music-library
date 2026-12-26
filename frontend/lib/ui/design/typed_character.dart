import 'package:flutter/widgets.dart';

import 'kept_characters.dart';
import 'tokens.dart';

final _kept = KeptCharacters<(String, double, FontWeight, Color)>();

/// Types [character] in the text typeface with the middle of its cell at
/// [middle], for prints made of many characters.
///
/// Every combination is laid out once and kept until the fonts change, so a
/// [color] or a [size] that changes from frame to frame may only take a few
/// values.
void typeCharacter(
  Canvas canvas,
  String character,
  Offset middle, {
  required double size,
  required FontWeight weight,
  required Color color,
}) {
  final painter = _kept.laidOut(
    (character, size, weight, color),
    () => TextSpan(
      text: character,
      style: TextStyle(
        fontFamily: OsmlTypeface.text.family,
        fontSize: size,
        fontWeight: weight,
        height: 1.3,
        color: color,
      ),
    ),
  );
  painter.paint(canvas, middle - painter.size.center(Offset.zero));
}
