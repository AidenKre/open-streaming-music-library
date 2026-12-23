import 'package:flutter/widgets.dart';

import 'tokens.dart';

final _laidOut = <(String, double, FontWeight, Color), TextPainter>{};

/// Types [character] in the text typeface with the middle of its cell at
/// [middle], for prints made of many characters.
///
/// Every combination is laid out once and kept, so a [color] or a [size] that
/// changes from frame to frame may only take a few values.
void typeCharacter(
  Canvas canvas,
  String character,
  Offset middle, {
  required double size,
  required FontWeight weight,
  required Color color,
}) {
  final painter = _laidOut[(character, size, weight, color)] ??= TextPainter(
    text: TextSpan(
      text: character,
      style: TextStyle(
        fontFamily: OsmlTypeface.text.family,
        fontSize: size,
        fontWeight: weight,
        height: 1.3,
        color: color,
      ),
    ),
    textDirection: TextDirection.ltr,
  )..layout();
  painter.paint(canvas, middle - painter.size.center(Offset.zero));
}
