import 'dart:async';

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'rough_cut.dart';

// The measures here are from the approved drawing: see tokens.dart.

/// How the block of a caret is printed: in [ink], [size] large, its edges up
/// to [amplitude] pixels off the line, and on it the letter it covers in
/// [paper].
typedef CaretPrint = ({Size size, double amplitude, Color ink, Color paper});

/// Prints the caret of a text field as a blinking block, with the letter it
/// covers on top of it. It is the painter over the text of a [RenderEditable],
/// whose own caret has to be clear.
class BlockCaret extends RenderEditablePainter {
  static const _shownFor = Duration(milliseconds: 667);
  static const _hiddenFor = Duration(milliseconds: 333);

  CaretPrint? _print;
  TextSpan? _hint;

  bool _isShown = false;

  /// Shows or hides the block next.
  Timer? _blink;

  /// [print] is null while the text has no caret. [hint] is what stands in its
  /// place while it is empty.
  void update({required CaretPrint? print, required TextSpan? hint}) {
    if (print == _print && hint == _hint) return;
    final isNew = _print == null;
    _print = print;
    _hint = hint;
    if (isNew || print == null) {
      startAgain();
    } else {
      notifyListeners();
    }
  }

  /// Shows the block for its full time from now on, so that it does not blink
  /// away while it moves.
  void startAgain() {
    _blink?.cancel();
    if (_print == null) {
      notifyListeners();
    } else {
      _show(true);
    }
  }

  void _show(bool isShown) {
    _isShown = isShown;
    _blink = Timer(isShown ? _shownFor : _hiddenFor, () => _show(!isShown));
    notifyListeners();
  }

  @override
  void dispose() {
    _blink?.cancel();
    super.dispose();
  }

  @override
  bool shouldRepaint(RenderEditablePainter? oldDelegate) => true;

  @override
  void paint(Canvas canvas, Size size, RenderEditable renderEditable) {
    final print = _print;
    final caret = renderEditable.selection;
    if (print == null || caret == null) return;
    if (!caret.isValid || !caret.isCollapsed) return;
    // While a finger drags the caret about, the editable draws it.
    if (!_isShown || renderEditable.floatingCursorOn) return;

    final block = _blockAt(caret, print.size, renderEditable);
    canvas.drawPath(
      cutRoughly(block, seed: 3, amplitude: print.amplitude),
      Paint()..color = print.ink,
    );

    final covered = _coveredBy(caret.extentOffset, renderEditable);
    if (covered == null) return;

    final letters = TextPainter(
      text: TextSpan(
        text: covered.print.text,
        style: covered.print.style!.copyWith(color: print.paper),
      ),
      textDirection: renderEditable.textDirection,
      textScaler: renderEditable.textScaler,
    )..layout();
    final place = covered.place;
    canvas
      ..save()
      ..clipRect(block);
    letters.paint(
      canvas,
      Offset(place.left, place.center.dy - letters.preferredLineHeight / 2),
    );
    canvas.restore();
    letters.dispose();
  }

  /// The place of the block at [caret], in the middle of its line. The height
  /// of the caret the [editable] has itself depends on the system.
  static Rect _blockAt(
    TextSelection caret,
    Size size,
    RenderEditable editable,
  ) {
    final foot = editable.getEndpointsForSelection(caret).single.point.dy;
    final middle = foot - editable.preferredLineHeight / 2;
    return Rect.fromLTWH(
      editable.getLocalRectForCaret(caret.extent).left,
      middle - size.height / 2,
      size.width,
      size.height,
    );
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
