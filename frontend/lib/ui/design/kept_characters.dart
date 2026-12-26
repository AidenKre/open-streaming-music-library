import 'package:flutter/widgets.dart';

/// Lays a character out once for each [Look] and keeps it until the fonts
/// change. Whoever holds this for less than the run of the app disposes of it.
class KeptCharacters<Look extends Object> {
  KeptCharacters() {
    PaintingBinding.instance.systemFonts.addListener(_drop);
  }

  final _laidOut = <Look, TextPainter>{};

  /// The character of [look], which says all that [text] depends on.
  TextPainter laidOut(Look look, TextSpan Function() text) => _laidOut[look] ??=
      TextPainter(text: text(), textDirection: TextDirection.ltr)..layout();

  void dispose() {
    PaintingBinding.instance.systemFonts.removeListener(_drop);
    _drop();
  }

  void _drop() {
    for (final painter in _laidOut.values) {
      painter.dispose();
    }
    _laidOut.clear();
  }
}
