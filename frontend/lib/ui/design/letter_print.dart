import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/widgets.dart' hide Image;

import 'ink_marks.dart';

/// The weight of the characters that wear a print and screen the second one.
const _markWeight = FontWeight.w700;

/// Letters as they came out of the press, and where [image] stands from the top
/// left corner of their text. Whoever holds it disposes of the image.
typedef PrintedLetters = ({Image image, Rect place});

/// How letters come out of the press.
enum LetterPrint {
  /// Clean, as in the font.
  plain,

  /// With a little toner missing.
  worn(wear: 0.3),

  /// Worn, over a second print in another ink, a little out of register.
  twice(wear: 0.8, shift: Offset(3, 2)),

  /// As [twice], further out of register, for larger letters.
  twiceWide(wear: 0.8, shift: Offset(4, 3)),

  /// As [twiceWide], and the end of the text is dragged off to the right.
  twiceSlipped(wear: 1, shift: Offset(4, 3), smear: 0.4);

  const LetterPrint({double wear = 0, Offset? shift, double smear = 0})
    : _wear = wear,
      _shift = shift,
      _smear = smear;

  /// How much toner is missing, 1 for the most.
  final double _wear;

  /// How far the second print is from the first; null for none.
  final Offset? _shift;

  /// How far the end is dragged off, as a part of the type size.
  final double _smear;

  /// Prints the text of [letters], which is laid out, with its letters
  /// [horizontalScale] of their width, [pixelRatio] pixels of the image to a
  /// logical one, and the second print [slip] further off than usual.
  PrintedLetters printOf(
    TextPainter letters, {
    required double horizontalScale,
    required Color secondInk,
    required Offset slip,
    required double pixelRatio,
  }) {
    final reach = letters._reach;
    // Whole pixels, so that the letters keep their place on the screen's.
    final pixels = Rect.fromLTRB(
      (reach.left * horizontalScale * pixelRatio).floorToDouble(),
      (reach.top * pixelRatio).floorToDouble(),
      (reach.right * horizontalScale * pixelRatio).ceilToDouble(),
      (reach.bottom * pixelRatio).ceilToDouble(),
    );
    final print = _pictureOf(letters, horizontalScale, secondInk, slip);
    final sized = _record(
      (canvas) => canvas
        ..translate(-pixels.left, -pixels.top)
        ..scale(pixelRatio)
        ..drawPicture(print),
    );
    final image = sized.toImageSync(
      pixels.width.toInt(),
      pixels.height.toInt(),
    );
    print.dispose();
    sized.dispose();
    return (
      image: image,
      place: pixels.topLeft / pixelRatio & pixels.size / pixelRatio,
    );
  }

  /// The print with the top left corner of the text at the origin.
  Picture _pictureOf(
    TextPainter letters,
    double horizontalScale,
    Color secondInk,
    Offset slip,
  ) {
    if (this == plain) {
      return _record((canvas) {
        canvas.scale(horizontalScale, 1);
        letters.paint(canvas, Offset.zero);
      });
    }
    final print = _record((canvas) {
      final marks = InkMarks();
      if (_shift case final shift?) {
        canvas
          ..save()
          ..translate(shift.dx + slip.dx, shift.dy + slip.dy)
          ..scale(horizontalScale, 1);
        _strikeScreened(canvas, letters, marks, secondInk);
        canvas.restore();
      }
      canvas.scale(horizontalScale, 1);
      _strikeWorn(canvas, letters, marks);
      marks.dispose();
    });
    // The ink bleeds into the paper round the letters.
    final bled = _record(
      (canvas) => canvas
        ..saveLayer(
          letters._reach,
          Paint()
            ..color = const Color(0x73000000)
            ..imageFilter = ImageFilter.blur(sigmaX: 2.4, sigmaY: 2.4),
        )
        ..drawPicture(print)
        ..restore()
        ..drawPicture(print),
    );
    print.dispose();
    return bled;
  }

  /// The second print: rows of characters, cut to the shape of the letters.
  void _strikeScreened(
    Canvas canvas,
    TextPainter letters,
    InkMarks marks,
    Color ink,
  ) {
    canvas.saveLayer(letters._reach, Paint());
    for (var row = 0; row * 7 < letters.height; row++) {
      final start = row.isOdd ? 2.6 : 0.0;
      for (var i = 0; i * 5.2 < letters.width + 5.2; i++) {
        marks.strike(
          canvas,
          (i + row).isEven ? '/' : '=',
          Offset(start + i * 5.2, row * 7 + 3),
          10,
          ink,
          weight: _markWeight,
        );
      }
    }
    canvas.saveLayer(letters._reach, Paint()..blendMode = BlendMode.dstIn);
    letters.paint(canvas, Offset.zero);
    canvas
      ..restore()
      ..restore();
  }

  void _strikeWorn(Canvas canvas, TextPainter letters, InkMarks marks) {
    canvas.saveLayer(letters._reach, Paint());
    letters.paint(canvas, Offset.zero);
    canvas.saveLayer(letters._reach, Paint()..blendMode = BlendMode.dstOut);
    final lines = letters.computeLineMetrics();
    for (final line in lines) {
      _strikeGaps(canvas, line, letters._fontSize, marks);
    }
    canvas
      ..restore()
      ..restore();
    // An empty text has no line.
    if (_smear > 0 && lines.isNotEmpty) {
      _strikeSmear(canvas, lines.last, letters, marks);
    }
  }

  /// Where toner is missing on [line]: specks, more of them towards the foot
  /// of the letters, and two streaks where the drum skipped.
  void _strikeGaps(
    Canvas canvas,
    LineMetrics line,
    double fontSize,
    InkMarks marks,
  ) {
    const characters = "#%@:;.*+~'`/\\|-_=x";
    const opaque = Color(0xFF000000);
    final scale = (fontSize / 100).clamp(0.5, 1.2);
    final seed = line.width.round() + line.lineNumber;

    final area = line.width * fontSize;
    final specks = (area / (170 * scale * scale) * _wear).round();
    for (var i = 0; i < specks; i++) {
      final down = math.pow(noise(i, seed, 12), 0.55);
      marks.strike(
        canvas,
        _pick(characters, noise(i, seed, 14)),
        Offset(
          line.left + noise(i, seed, 11) * line.width,
          line.baseline + fontSize * (0.95 * down - 0.825),
        ),
        (7 + noise(i, seed, 13) * 9) * scale,
        opaque,
        weight: _markWeight,
      );
    }

    for (final (i, character) in const ['-', '='].indexed) {
      final y =
          line.baseline +
          fontSize * (0.36 * i + 0.2 * noise(i, seed, 15) - 0.605);
      final start = noise(i, seed, 16) * line.width * 0.5;
      final end = start + line.width * (0.25 + 0.4 * noise(i, seed, 17));
      for (var x = start; x < end; x += 5 * scale) {
        if (noise(x.round(), seed, 18 + i) < 0.25) continue;
        final off = (noise(x.round(), i, seed) - 0.5) * 2;
        marks.strike(
          canvas,
          character,
          Offset(line.left + x, y + off),
          11 * scale,
          opaque,
          weight: _markWeight,
        );
      }
    }
  }

  void _strikeSmear(
    Canvas canvas,
    LineMetrics line,
    TextPainter letters,
    InkMarks marks,
  ) {
    final ink = letters.text!.style!.color!;
    final fontSize = letters._fontSize;
    final top = line.baseline - 0.695 * fontSize + 4;
    for (var row = 0; row * 8 <= 0.7 * fontSize; row++) {
      if (noise(row, line.lineNumber, 41) < 0.3) continue;
      final length =
          _smear * fontSize * (0.25 + 0.75 * noise(row, line.lineNumber, 42));
      for (var x = 0.0; x < length; x += 6.5) {
        final faded = x / length;
        if (noise(x.round(), row, 43) < 0.2 + 0.5 * faded) continue;
        marks.strike(
          canvas,
          _pick('=-~-_=.-', noise(x.round(), row, 44)),
          Offset(line.left + line.width + 2 + x, top + row * 8),
          11,
          ink.withValues(alpha: 0.85 - 0.75 * faded),
          weight: _markWeight,
        );
      }
    }
  }
}

String _pick(String characters, double part) =>
    characters[(part * characters.length).floor()];

Picture _record(void Function(Canvas canvas) paint) {
  final recorder = PictureRecorder();
  paint(Canvas(recorder));
  return recorder.endRecording();
}

extension on TextPainter {
  double get _fontSize => textScaler.scale(text!.style!.fontSize!);

  /// All that a print of these letters may touch.
  Rect get _reach => (Offset.zero & size).inflate(_fontSize);
}
