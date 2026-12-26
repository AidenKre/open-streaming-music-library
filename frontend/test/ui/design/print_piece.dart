import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/render_capture.dart';

/// A theme of full red, green and blue on black, to tell the inks of a
/// painting apart: the letters green, the second ink red, an error blue, a
/// strong border yellow, a border cyan, paper grey and muted text white.
final plainInks = OsmlTokens(
  color: (token) => switch (token) {
    .text => const Color(0xFF00FF00),
    .secondInk => const Color(0xFFFF0000),
    .error || .firstInk => const Color(0xFF0000FF),
    .background || .shadow => const Color(0xFF000000),
    .borderStrong => const Color(0xFFFFFF00),
    .border => const Color(0xFF00FFFF),
    .panel || .panelAlt => const Color(0xFF606060),
    _ => const Color(0xFFFFFFFF),
  },
);

/// Whether a pixel of these parts, each from 0 to 255, is of the ink looked
/// for.
typedef InkTest = bool Function(int red, int green, int blue);

// The inks of [plainInks], also where a mark covers a part of the pixel only.
bool blueInk(int red, int green, int blue) =>
    blue > 60 && red < 60 && green < 60;
bool redInk(int red, int green, int blue) =>
    red > 60 && green < 40 && blue < 40;
bool greenInk(int red, int green, int blue) =>
    red < 60 && green > 90 && blue < 60;
bool yellowInk(int red, int green, int blue) =>
    red > 90 && green > 90 && blue < 60;
bool cyanInk(int red, int green, int blue) =>
    red < 60 && green > 90 && blue > 90;
bool whiteInk(int red, int green, int blue) =>
    red > 120 && green > 120 && blue > 120;

/// Whether a pixel is wholly of the paper of [plainInks].
bool plainPaper(int red, int green, int blue) =>
    red == 0x60 && green == 0x60 && blue == 0x60;

final _sheet = GlobalKey();

/// How far from the edges of the sheet [pumpPiece] puts a piece.
const pieceMargin = 60.0;

/// Lays [piece] out on a sheet of the theme's background, in at most [width],
/// at a system text scale of [textScale] and on a screen with [pixelRatio]
/// pixels to a logical one. The sheet stays the same from pump to pump, so a
/// second one updates the piece.
Future<void> pumpPiece(
  WidgetTester tester,
  Widget piece, {
  double width = double.infinity,
  double textScale = 1,
  double pixelRatio = 1,
  OsmlTokens tokens = OsmlTokens.dark,
}) => tester.pumpWidget(
  MediaQuery(
    data: MediaQueryData(
      textScaler: TextScaler.linear(textScale),
      devicePixelRatio: pixelRatio,
    ),
    child: OsmlTheme(
      tokens: tokens,
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: RepaintBoundary(
          key: _sheet,
          child: ColoredBox(
            color: tokens.color(.background),
            child: Padding(
              padding: const EdgeInsets.all(pieceMargin),
              child: OverflowBox(
                alignment: Alignment.topLeft,
                minWidth: 0,
                maxWidth: width,
                minHeight: 0,
                maxHeight: double.infinity,
                child: piece,
              ),
            ),
          ),
        ),
      ),
    ),
  ),
);

/// The lines of text [piece] shows, each where its letters stand from the top
/// left corner of the piece.
List<({String text, Rect rect})> linesOf(WidgetTester tester, Finder piece) => [
  for (final line in placesOn(tester.element(piece))['texts']! as List<Object>)
    _lineOf(line as Map<String, Object>),
];

/// Checks that all that [piece] types is on it, and that no line runs into
/// another. A sign that is printed twice does not run into itself. A failure
/// calls the piece [name].
void expectLinesFit(WidgetTester tester, Finder piece, {required String name}) {
  final room = (Offset.zero & tester.getSize(piece)).inflate(1);
  final lines = linesOf(tester, piece);
  for (final (at, line) in lines.indexed) {
    expect(
      room.expandToInclude(line.rect),
      room,
      reason: '"${line.text}" leaves $name',
    );
    for (final other in lines.skip(at + 1)) {
      final apart = (other.rect.topLeft - line.rect.topLeft).distance;
      if (other.text == line.text && apart < 3) continue;
      expect(
        line.rect.deflate(3).overlaps(other.rect.deflate(3)),
        isFalse,
        reason: '"${line.text}" and "${other.text}" of $name',
      );
    }
  }
}

({String text, Rect rect}) _lineOf(Map<String, Object> line) =>
    (text: line['text']! as String, rect: _rectOf(line));

/// All in sight in [piece] that can be pressed, or could if it were not off,
/// each by its kind and its spoken label, 'button Play', and where it is from
/// the top left corner of the piece.
List<({String name, Rect rect})> targetsOf(WidgetTester tester, Finder piece) =>
    [
      for (final target
          in (placesOn(tester.element(piece))['targets']! as List<Object>)
              .cast<Map<String, Object>>())
        (name: target['name']! as String, rect: _rectOf(target)),
    ];

Rect _rectOf(Map<String, Object> place) {
  final [left, top, width, height] = place['rect']! as List<double>;
  return Rect.fromLTWH(left, top, width, height);
}

/// The pixels of a sheet, one for each logical pixel.
class Painting {
  Painting._(this._bytes, this._width);

  final Uint8List _bytes;
  final int _width;

  bool looksLike(Painting other) => listEquals(_bytes, other._bytes);

  /// The colour of the pixel at [place] from the top left corner of the piece.
  Color colorAt(Offset place) {
    final (x, y) = (place.dx + pieceMargin, place.dy + pieceMargin);
    final i = (y.floor() * _width + x.floor()) * 4;
    return Color.fromARGB(
      _bytes[i + 3],
      _bytes[i],
      _bytes[i + 1],
      _bytes[i + 2],
    );
  }

  /// The least rectangle that holds the pixels of [ink], those in [within]
  /// only when it is given; null when there is none. Both are from the top
  /// left corner of the piece.
  Rect? boundsOf(InkTest ink, {Rect? within}) {
    Rect? bounds;
    for (var i = 0; i < _bytes.length; i += 4) {
      if (!ink(_bytes[i], _bytes[i + 1], _bytes[i + 2])) continue;
      final pixel = Rect.fromLTWH(
        (i ~/ 4) % _width - pieceMargin,
        (i ~/ 4) ~/ _width - pieceMargin,
        1,
        1,
      );
      if (within != null && !within.contains(pixel.center)) continue;
      bounds = bounds?.expandToInclude(pixel) ?? pixel;
    }
    return bounds;
  }
}

/// What [pumpPiece] has put on the sheet.
Future<Painting> paintingOf(WidgetTester tester) async {
  final sheet =
      _sheet.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final painting = await tester.runAsync(() async {
    final image = await sheet.toImage();
    final data = await image.toByteData();
    final width = image.width;
    image.dispose();
    return Painting._(data!.buffer.asUint8List(), width);
  });
  return painting!;
}
