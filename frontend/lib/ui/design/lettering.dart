import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'letter_print.dart';
import 'osml_theme.dart';
import 'tokens.dart';
import 'word_cut.dart';

/// Text whose letters are laid out and printed at the horizontal scale of its
/// step. What is printed past its box is not clipped.
class Lettering extends StatelessWidget {
  const Lettering(
    this.text, {
    super.key,
    required this.step,
    required this.ink,
    this.print = LetterPrint.plain,
    this.slip = Offset.zero,
    this.textAlign = TextAlign.start,
    this.maxLines,
  });

  final String text;
  final OsmlType step;
  final Color ink;
  final LetterPrint print;

  /// How far the second print of [print] is from its usual place.
  final Offset slip;

  final TextAlign textAlign;

  /// A longer text is cut at a word and ends in '…' on the last of these
  /// lines; null for no limit.
  final int? maxLines;

  @override
  Widget build(BuildContext context) => _PrintedLetters(
    setting: (
      text: text,
      style: context.osml.type(step).copyWith(height: 1.1),
      horizontalScale: context.osml.horizontalScale(step),
      textAlign: textAlign,
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: maxLines,
    ),
    look: (
      ink: ink,
      secondInk: context.osml.color(.secondInk),
      print: print,
      pixelRatio: MediaQuery.devicePixelRatioOf(context),
    ),
    slip: slip,
  );
}

/// What the layout of the letters depends on, beside the room they have.
typedef _Setting = ({
  String text,
  TextStyle style,
  double horizontalScale,
  TextAlign textAlign,
  TextDirection textDirection,
  TextScaler textScaler,
  int? maxLines,
});

/// What is printed anew in the same layout when it changes.
typedef _Look = ({
  Color ink,
  Color secondInk,
  LetterPrint print,
  double pixelRatio,
});

/// The first and the last line keep the room the font gives them.
const _heightBehavior = TextHeightBehavior(
  applyHeightToFirstAscent: false,
  applyHeightToLastDescent: false,
);

/// Builds the paragraph of the text that is left when it is cut.
class _PrintedLetters extends AbstractLayoutBuilder<String> {
  const _PrintedLetters({
    required this.setting,
    required this.look,
    required this.slip,
  });

  final _Setting setting;
  final _Look look;
  final Offset slip;

  @override
  Widget Function(BuildContext context, String shown) get builder =>
      (context, shown) => RichText(
        text: TextSpan(text: shown, style: setting.style),
        textAlign: setting.textAlign,
        textDirection: setting.textDirection,
        textScaler: setting.textScaler,
        textHeightBehavior: _heightBehavior,
      );

  @override
  bool updateShouldRebuild(_PrintedLetters oldWidget) =>
      setting != oldWidget.setting;

  @override
  _RenderPrintedLetters createRenderObject(BuildContext context) =>
      _RenderPrintedLetters(setting, look, slip);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderPrintedLetters renderObject,
  ) => renderObject
    ..setting = setting
    ..look = look
    ..slip = slip;
}

/// Lays its paragraph out in the room its narrow letters have, and prints it.
/// The paragraph itself never paints.
class _RenderPrintedLetters extends RenderBox
    with
        RenderObjectWithChildMixin<RenderParagraph>,
        RenderObjectWithLayoutCallbackMixin,
        RenderAbstractLayoutBuilderMixin<String, RenderParagraph> {
  _RenderPrintedLetters(this._setting, this._look, this._slip);

  _Setting _setting;
  set setting(_Setting value) {
    if (value == _setting) return;
    _setting = value;
    _forgetPrints();
    markNeedsLayout();
  }

  _Look _look;
  set look(_Look value) {
    if (value == _look) return;
    _look = value;
    _forgetPrints();
    markNeedsPaint();
  }

  Offset _slip;
  set slip(Offset value) {
    if (value == _slip) return;
    _slip = value;
    markNeedsPaint();
  }

  /// The text as it is shown, cut when it is too long.
  @override
  String get layoutInfo => _shown;
  String _shown = '';

  /// What has been printed for each slip, kept until the text, its layout or
  /// its look changes.
  final _prints = <Offset, PrintedLetters>{};

  void _forgetPrints() {
    for (final print in _prints.values) {
      print.image.dispose();
    }
    _prints.clear();
  }

  double get _horizontalScale => _setting.horizontalScale;

  /// The letters of [text], not laid out yet.
  TextPainter _lettersOf(String text, {Color? ink}) => TextPainter(
    text: TextSpan(
      text: text,
      style: _setting.style.copyWith(color: ink),
    ),
    textAlign: _setting.textAlign,
    textDirection: _setting.textDirection,
    textScaler: _setting.textScaler,
    maxLines: _setting.maxLines,
    textHeightBehavior: _heightBehavior,
  );

  /// Reads something off the letters of the whole text, laid out in the room
  /// of [constraints].
  T _measure<T>(
    BoxConstraints constraints,
    T Function(TextPainter letters) read,
  ) {
    final letters = _lettersOf(_setting.text)
      ..layout(
        minWidth: constraints.minWidth / _horizontalScale,
        maxWidth: constraints.maxWidth / _horizontalScale,
      );
    final result = read(letters);
    letters.dispose();
    return result;
  }

  Size _sizeOf(TextPainter letters, BoxConstraints constraints) => constraints
      .constrain(Size(letters.width * _horizontalScale, letters.height));

  @override
  double computeMinIntrinsicWidth(double height) => _measure(
    const BoxConstraints(),
    (letters) => letters.minIntrinsicWidth * _horizontalScale,
  );

  @override
  double computeMaxIntrinsicWidth(double height) => _measure(
    const BoxConstraints(),
    (letters) => letters.maxIntrinsicWidth * _horizontalScale,
  );

  @override
  double computeMinIntrinsicHeight(double width) =>
      computeMaxIntrinsicHeight(width);

  @override
  double computeMaxIntrinsicHeight(double width) =>
      _measure(BoxConstraints(maxWidth: width), (letters) => letters.height);

  @override
  Size computeDryLayout(BoxConstraints constraints) =>
      _measure(constraints, (letters) => _sizeOf(letters, constraints));

  @override
  double? computeDryBaseline(
    BoxConstraints constraints,
    TextBaseline baseline,
  ) => _measure(
    constraints,
    (letters) => letters.computeDistanceToActualBaseline(baseline),
  );

  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) =>
      child!.getDistanceToActualBaseline(baseline);

  @override
  void performLayout() {
    final maxWidth = constraints.maxWidth / _horizontalScale;
    final before = (_shown, child?.size);
    final width = _measure(constraints, (letters) {
      size = _sizeOf(letters, constraints);
      _shown = cutAtWord(letters, maxWidth: maxWidth);
      return letters.width;
    });
    runLayoutCallback();
    final paragraph = child!
      ..layout(
        BoxConstraints(minWidth: width, maxWidth: maxWidth),
        parentUsesSize: true,
      );
    if ((_shown, paragraph.size) != before) _forgetPrints();
  }

  @override
  bool hitTestSelf(Offset position) => true;

  @override
  void applyPaintTransform(RenderObject child, Matrix4 transform) =>
      transform.scaleByDouble(_horizontalScale, 1, 1, 1);

  @override
  void paint(PaintingContext context, Offset offset) {
    final (:image, :place) = _prints[_slip] ??= _print();
    // Between two pixels of the screen the image would blur.
    final ratio = _look.pixelRatio;
    final corner = Offset(
      (offset.dx * ratio).round() / ratio,
      (offset.dy * ratio).round() / ratio,
    );
    context.canvas.drawImageRect(
      image,
      Offset.zero & Size(image.width.toDouble(), image.height.toDouble()),
      place.shift(corner),
      Paint()..filterQuality = FilterQuality.low,
    );
  }

  PrintedLetters _print() {
    final (:ink, :secondInk, :print, :pixelRatio) = _look;
    final room = child!.constraints;
    final letters = _lettersOf(_shown, ink: ink)
      ..layout(minWidth: room.minWidth, maxWidth: room.maxWidth);
    final printed = print.printOf(
      letters,
      horizontalScale: _horizontalScale,
      secondInk: secondInk,
      slip: _slip,
      pixelRatio: pixelRatio,
    );
    letters.dispose();
    return printed;
  }

  @override
  void dispose() {
    _forgetPrints();
    super.dispose();
  }
}
