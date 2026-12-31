import 'package:flutter/widgets.dart';

/// The text of [letters], which are laid out at [maxWidth], as their
/// [TextPainter.maxLines] have room for it.
///
/// A longer one ends in '…' after the last whole word that fits on the last
/// line, or within a word that is too long for that line alone.
String cutAtWord(TextPainter letters, {required double maxWidth}) {
  final text = letters.plainText;
  final maxLines = letters.maxLines;
  if (maxLines == null || !letters.didExceedMaxLines) return text;

  var start = 0;
  for (var line = 1; line < maxLines; line++) {
    start = letters.getLineBoundary(TextPosition(offset: start)).end;
    if (text.startsWith('\n', start)) start++;
  }
  final lastLine = text.substring(start).split('\n').first;

  final ruler = TextPainter(
    textDirection: letters.textDirection,
    textScaler: letters.textScaler,
  );
  bool fits(String cut) {
    ruler
      ..text = TextSpan(text: '$cut…', style: letters.text!.style)
      ..layout();
    return ruler.width <= maxWidth;
  }

  final cut =
      _wordByWord(lastLine).takeWhile(fits).lastOrNull ??
      _letterByLetter(lastLine).takeWhile(fits).lastOrNull ??
      '';
  ruler.dispose();
  return '${text.substring(0, start)}$cut…';
}

Iterable<String> _wordByWord(String line) =>
    RegExp(r'\S+').allMatches(line).map((word) => line.substring(0, word.end));

Iterable<String> _letterByLetter(String line) sync* {
  var end = 0;
  for (final letter in line.characters) {
    yield line.substring(0, end += letter.length);
  }
}
