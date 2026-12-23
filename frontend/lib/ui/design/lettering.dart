import 'dart:ui' show Picture;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'letter_print.dart';
import 'osml_theme.dart';
import 'tokens.dart';

/// Text whose letters are laid out and printed at the horizontal scale of its
/// step. What is printed past its box is not clipped.
class Lettering extends StatelessWidget {
  const Lettering(
    this.text, {
    super.key,
    required this.step,
    required this.ink,
    this.print = LetterPrint.plain,
    this.textAlign = TextAlign.start,
    this.maxLines,
  });

  final String text;
  final OsmlType step;
  final Color ink;
  final LetterPrint print;
  final TextAlign textAlign;

  /// A longer text ends in '…' on the last of these lines; null for no limit.
  final int? maxLines;

  @override
  Widget build(BuildContext context) => _PrintedLetters(
    horizontalScale: context.osml.horizontalScale(step),
    look: (
      ink: ink,
      secondInk: context.osml.color(.secondInk),
      print: print,
      textAlign: textAlign,
    ),
    child: RichText(
      text: TextSpan(
        text: text,
        style: context.osml.type(step).copyWith(height: 1.1),
      ),
      textAlign: textAlign,
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: maxLines,
      overflow: maxLines == null ? .clip : .ellipsis,
      // The first and the last line keep the room the font gives them.
      textHeightBehavior: const TextHeightBehavior(
        applyHeightToFirstAscent: false,
        applyHeightToLastDescent: false,
      ),
    ),
  );
}

/// What is printed anew in the same layout when it changes.
typedef _Look = ({
  Color ink,
  Color secondInk,
  LetterPrint print,
  TextAlign textAlign,
});

class _PrintedLetters extends SingleChildRenderObjectWidget {
  const _PrintedLetters({
    required this.horizontalScale,
    required this.look,
    required RichText super.child,
  });

  final double horizontalScale;
  final _Look look;

  @override
  _RenderPrintedLetters createRenderObject(BuildContext context) =>
      _RenderPrintedLetters(horizontalScale, look);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderPrintedLetters renderObject,
  ) => renderObject
    ..horizontalScale = horizontalScale
    ..look = look;
}

/// Lays its paragraph out in the room its narrow letters have, and prints it.
/// The paragraph never paints: it would clip a text that is cut.
class _RenderPrintedLetters extends RenderBox
    with RenderObjectWithChildMixin<RenderParagraph> {
  _RenderPrintedLetters(this._horizontalScale, this._look);

  double _horizontalScale;
  set horizontalScale(double value) {
    if (value == _horizontalScale) return;
    _horizontalScale = value;
    markNeedsLayout();
  }

  _Look _look;
  set look(_Look value) {
    if (value == _look) return;
    _look = value;
    _forgetPicture();
    markNeedsPaint();
  }

  /// What is printed, kept until the text, its layout or its look changes.
  Picture? _picture;

  void _forgetPicture() {
    _picture?.dispose();
    _picture = null;
  }

  BoxConstraints _unscaled(BoxConstraints constraints) => constraints.copyWith(
    minWidth: constraints.minWidth / _horizontalScale,
    maxWidth: constraints.maxWidth / _horizontalScale,
  );

  Size _scaled(Size size) => Size(size.width * _horizontalScale, size.height);

  @override
  double computeMinIntrinsicWidth(double height) =>
      child!.getMinIntrinsicWidth(height) * _horizontalScale;

  @override
  double computeMaxIntrinsicWidth(double height) =>
      child!.getMaxIntrinsicWidth(height) * _horizontalScale;

  @override
  double computeMinIntrinsicHeight(double width) =>
      child!.getMinIntrinsicHeight(width / _horizontalScale);

  @override
  double computeMaxIntrinsicHeight(double width) =>
      child!.getMaxIntrinsicHeight(width / _horizontalScale);

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.constrain(
    _scaled(child!.getDryLayout(_unscaled(constraints))),
  );

  @override
  double? computeDryBaseline(
    BoxConstraints constraints,
    TextBaseline baseline,
  ) => child!.getDryBaseline(_unscaled(constraints), baseline);

  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) =>
      child!.getDistanceToActualBaseline(baseline);

  @override
  void performLayout() {
    final paragraph = child!
      ..layout(_unscaled(constraints), parentUsesSize: true);
    size = constraints.constrain(_scaled(paragraph.size));
    _forgetPicture();
  }

  @override
  bool hitTestSelf(Offset position) => true;

  @override
  void applyPaintTransform(RenderObject child, Matrix4 transform) =>
      transform.scaleByDouble(_horizontalScale, 1, 1, 1);

  @override
  void paint(PaintingContext context, Offset offset) {
    context.canvas
      ..save()
      ..translate(offset.dx, offset.dy)
      ..drawPicture(_picture ??= _print())
      ..restore();
  }

  Picture _print() {
    final (:ink, :secondInk, :print, :textAlign) = _look;
    final paragraph = child!;
    final room = paragraph.constraints;
    final letters = TextPainter(
      text: TextSpan(
        text: paragraph.text.toPlainText(),
        style: paragraph.text.style!.copyWith(color: ink),
      ),
      textAlign: textAlign,
      textDirection: paragraph.textDirection,
      textScaler: paragraph.textScaler,
      maxLines: paragraph.maxLines,
      ellipsis: paragraph.overflow == .ellipsis ? '…' : null,
      textHeightBehavior: paragraph.textHeightBehavior,
    )..layout(minWidth: room.minWidth, maxWidth: room.maxWidth);
    final picture = print.pictureOf(
      letters,
      horizontalScale: _horizontalScale,
      secondInk: secondInk,
    );
    letters.dispose();
    return picture;
  }

  @override
  void dispose() {
    _forgetPicture();
    super.dispose();
  }
}
