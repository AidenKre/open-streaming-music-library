import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Prints the letter that a block caret covers again on top of it, in the
/// colour of the paper, whenever the caret is on.
class LetterOnCaret extends RenderEditablePainter {
  Color? _paper;
  TextSpan? _hint;

  /// Makes this the painter over the text of [editable].
  void attachTo(RenderEditable editable) {
    editable
      ..foregroundPainter = this
      ..showCursor.addListener(notifyListeners);
  }

  /// [paper] is null while the text has no caret. [hint] is what stands in its
  /// place while it is empty.
  void update({required Color? paper, required TextSpan? hint}) {
    if (paper == _paper && hint == _hint) return;
    _paper = paper;
    _hint = hint;
    notifyListeners();
  }

  @override
  bool shouldRepaint(RenderEditablePainter? oldDelegate) => true;

  @override
  void paint(Canvas canvas, Size size, RenderEditable renderEditable) {
    final paper = _paper;
    final caret = renderEditable.selection;
    if (paper == null || caret == null) return;
    if (!caret.isValid || !caret.isCollapsed) return;
    if (!renderEditable.showCursor.value) return;

    final covered = _coveredBy(caret.extentOffset, renderEditable);
    if (covered == null) return;

    final letters = TextPainter(
      text: TextSpan(
        text: covered.print.text,
        style: covered.print.style!.copyWith(color: paper),
      ),
      textDirection: renderEditable.textDirection,
      textScaler: renderEditable.textScaler,
    )..layout();
    final place = covered.place;
    canvas
      ..save()
      ..clipRect(renderEditable.getLocalRectForCaret(caret.extent));
    letters.paint(
      canvas,
      Offset(place.left, place.center.dy - letters.preferredLineHeight / 2),
    );
    canvas.restore();
    letters.dispose();
  }

  /// What stands at [offset], and where; null at the end of a line.
  ({TextSpan print, Rect place})? _coveredBy(
    int offset,
    RenderEditable editable,
  ) {
    final text = editable.plainText;
    if (text.isEmpty) {
      final hint = _hint;
      if (hint == null) return null;
      return (
        print: hint,
        place: Rect.fromLTWH(0, 0, 0, editable.preferredLineHeight),
      );
    }

    final letter = text.substring(offset).characters.firstOrNull;
    if (letter == null || letter == '\n') return null;
    final place = editable
        .getBoxesForSelection(
          TextSelection(
            baseOffset: offset,
            extentOffset: offset + letter.length,
          ),
        )
        .firstOrNull;
    if (place == null) return null;
    return (
      print: TextSpan(text: letter, style: editable.text!.style),
      place: place.toRect(),
    );
  }
}
