// A cover printed in typed characters: how large the print and its characters
// are, which character stands where, and in which colour.
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' show Color, Offset, Rect;

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/character_masks.dart';
import 'package:frontend/ui/design/cover_print.dart';
import 'package:frontend/ui/design/cover_print_job.dart';

import '../../helpers/painted_pixels.dart';

void main() {
  _sizeTests();
  _characterSizeTests();
  _colourTests();
  _characterTests();
  _inkTests();
  _contrastTests();
  _cutTests();
}

void _characterSizeTests() {
  test('the characters of a small cover are 2.2 wide, give or take a tenth, '
      'however many pixels there are to one', () {
    for (final pixelRatio in [1.0, 2.0, 3.0]) {
      for (var width = 36; width <= 136; width++) {
        final (width: pixels, :columns) = coverPrintSizeFor(
          width.toDouble(),
          pixelRatio: pixelRatio,
        );
        final reason = '$width at $pixelRatio';
        expect(pixels, greaterThanOrEqualTo(width * pixelRatio));
        expect(width / columns, closeTo(2.2, 0.22), reason: reason);
      }
    }
  });
}

void _sizeTests() {
  // Drawn width, pixels to a logical one, pixels of the print, characters.
  for (final (width, ratio, pixels, columns) in [
    (40.0, 3.0, 128, 18),
    (40.0, 2.0, 80, 17),
    (40.0, 1.0, 40, 17),
    (38.0, 1.0, 40, 17),
    (128.0, 1.0, 128, 55),
    (129.0, 1.0, 144, 62),
    (166.0, 2.0, 360, 62),
    (354.0, 2.0, 720, 94),
    (354.0, 3.0, 1152, 100),
    (236.0, 3.0, 720, 63),
    (900.0, 3.0, 2048, 178),
    (0.0, 2.0, 36, 8),
  ]) {
    test('a cover $width wide with $ratio pixels to one is printed $pixels '
        'pixels wide with $columns characters in a row', () {
      expect(coverPrintSizeFor(width, pixelRatio: ratio), (
        width: pixels,
        columns: columns,
      ));
    });
  }

  test('a grid that grows pixel by pixel has few widths of prints, none '
      'smaller than the cover or a sixth larger', () {
    final widths = <int>{};
    for (var width = 100; width <= 400; width++) {
      final print = coverPrintSizeFor(width.toDouble(), pixelRatio: 2).width;
      expect(print, greaterThanOrEqualTo(2 * width));
      expect(print, lessThan(2 * width * 7 / 6));
      widths.add(print);
    }
    expect(widths.length, lessThanOrEqualTo(13));
  });

  test('the characters of a cover are as large as in the drawing, give or take '
      'a tenth', () {
    for (var width = 40; width <= 640; width++) {
      final columns = coverPrintSizeFor(
        width.toDouble(),
        pixelRatio: 3,
      ).columns;
      final drawn = (width / 62).clamp(2.2, 3.6);
      expect(width / columns, closeTo(drawn, 0.1 * drawn), reason: '$width');
    }
  });
}

/// 248 pixels are 62 characters of 4 pixels each.
const _size = (width: 248, columns: 62);

/// A picture [width] by [height] with the colour that [colourAt] has for each
/// place, given as parts of the width and the height.
PicturePixels _picture(
  Color Function(double u, double v) colourAt, {
  int width = 124,
  int height = 124,
}) {
  final rgba = BytesBuilder();
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final color = colourAt((x + 0.5) / width, (y + 0.5) / height);
      rgba.add([
        for (final part in [color.r, color.g, color.b, color.a])
          (part * 255).round(),
      ]);
    }
  }
  return (rgba: rgba.takeBytes(), width: width, height: height);
}

/// Masks [width] by [height] pixels, full of ink for the characters that
/// [inked] picks and empty for the others.
CharacterMasks _masks(
  bool Function(InkCharacter character) inked, {
  required int width,
  required int height,
}) => CharacterMasks(
  characters: coverCharacters,
  width: width,
  height: height,
  ink: Uint8List.fromList([
    for (final character in coverCharacters)
      for (var pixel = 0; pixel < width * height; pixel++)
        inked(character) ? 255 : 0,
  ]),
);

const _inks = (
  text: Color(0xFFFFFFFF),
  first: Color(0xFF00FF80),
  second: Color(0xFFFF8000),
);

/// The print of [picture] with only the characters that [inked] picks, each a
/// block larger than its cell, or a dot of two by two pixels in its middle.
_Print _printed(
  PicturePixels picture, {
  CoverDrawing drawing = printInFullColour,
  bool Function(InkCharacter character) inked = _all,
  bool asDots = false,
}) => _Print(
  drawing(
    CoverPrintJob(
      picture: picture,
      size: _size,
      masks: asDots
          ? _masks(inked, width: 2, height: 2)
          : _masks(inked, width: 6, height: 8),
      inks: _inks,
      seed: 3,
    ),
  ),
);

bool _all(InkCharacter character) => true;
bool _none(InkCharacter character) => false;

/// Where nothing is printed.
const _clear = Color(0x00000000);

const _whole = Rect.fromLTWH(0, 0, 248, 248);

class _Print {
  _Print(Uint8List rgba)
    : _pixels = PaintedPixels(rgba, width: 248, height: 248) {
    expect(rgba, hasLength(248 * 248 * 4));
  }

  final PaintedPixels _pixels;

  List<Color> colours([Rect area = _whole]) => [
    for (final pixel in _pixels.pixelsIn(area)) pixel.color,
  ];

  /// The colour that most pixels of [area] have.
  Color most([Rect area = _whole]) {
    final counts = <Color, int>{};
    for (final color in colours(area)) {
      counts[color] = (counts[color] ?? 0) + 1;
    }
    return counts.entries.reduce((a, b) => a.value >= b.value ? a : b).key;
  }

  /// The middles of the pixels that are not as in [other].
  List<Offset> unlike(_Print other) {
    final others = other.colours();
    return [
      for (final (index, (:at, :color)) in _pixels.pixelsIn(_whole).indexed)
        if (color != others[index]) at,
    ];
  }
}

Color _grey(double light) =>
    Color.from(alpha: 1, red: light, green: light, blue: light);

const _red = Color(0xFFCC3300);
const _green = Color(0xFF00CC33);
const _blue = Color(0xFF3300CC);

void _colourTests() {
  test("a character has the picture's own colour, lifted and not toned "
      'down', () {
    final print = _printed(_picture((_, _) => const Color(0xFFCC3366)));

    // 1 - (1 - part)^1.5 for the parts 0.8, 0.2 and 0.4.
    final Color(:a, :r, :g, :b) = print.most();
    expect(a, 1);
    expect(r * 255, closeTo(232.2, 1));
    expect(g * 255, closeTo(72.5, 1));
    expect(b * 255, closeTo(136.5, 1));
  });

  test('between the characters lies a faint wash of the colour, which the '
      'paper shows through', () {
    final print = _printed(_picture((_, _) => _grey(1)), inked: _none);

    for (final color in print.colours()) {
      // From 0.32 * 0.6 to 0.32.
      expect(color.a, inInclusiveRange(0.19, 0.325));
      expect([color.r, color.g, color.b], everyElement(color.a));
    }
    expect(print.colours().toSet().length, greaterThan(20));
  });

  test('where the picture is black the print is clear, with a little dirt', () {
    final print = _printed(
      _picture((u, _) => _grey(u < 0.5 ? 0 : 1)),
    ).colours(const Rect.fromLTWH(0, 0, 100, 248));

    expect(print.where((color) => color == _clear).length, greaterThan(10000));
    expect(print.where((color) => color != _clear), isNotEmpty);
    // The dirt is black too, and lets some of the paper through.
    for (final Color(:a, :r, :g, :b) in print) {
      expect(a, lessThan(0.9));
      expect([r, g, b], everyElement(0));
    }
  });

  test('ink over the wash has the colour of the wash, multiplied by how much '
      'of the paper the two cover', () {
    final masks = CharacterMasks(
      characters: coverCharacters,
      width: 6,
      height: 8,
      // Half as much ink as there can be.
      ink: Uint8List(coverCharacters.length * 6 * 8)
        ..fillRange(0, coverCharacters.length * 6 * 8, 128),
    );
    final print = _Print(
      printInFullColour(
        CoverPrintJob(
          picture: _picture((_, _) => const Color(0xFFCC3366)),
          size: _size,
          masks: masks,
          inks: _inks,
          seed: 3,
        ),
      ),
    );

    final covers = {for (final color in print.colours()) color.a};
    expect(covers.where((cover) => cover > 0.4 && cover < 0.9), isNotEmpty);
    for (final Color(:a, :r, :g, :b) in print.colours()) {
      // 1 - (1 - part)^1.5 for the parts 0.8, 0.2 and 0.4.
      expect(r, closeTo(a * 0.9106, 0.006));
      expect(g, closeTo(a * 0.2845, 0.006));
      expect(b, closeTo(a * 0.5352, 0.006));
    }
  });
}

void _characterTests() {
  test('the heaviest characters stand where the picture is light, none where '
      'it is dark', () {
    final picture = _picture((u, _) => _grey(u < 0.5 ? 0.25 : 0.9));

    final heavy = _printed(
      picture,
      inked: (character) => character.$2 == 800,
    ).unlike(_printed(picture, inked: _none));

    expect(heavy.where((at) => at.dx < 112), isEmpty);
    expect(heavy.where((at) => at.dx > 128).length, greaterThan(20000));
  });

  for (final (name, color, heaviest) in [
    ('red', const Color(0xFFFF6666), {'&'}),
    ('yellow', const Color(0xFFFFE633), {'&'}),
    ('green', const Color(0xFF66FF33), {'#'}),
    ('blue', const Color(0xFF6666FF), {'#'}),
    ('grey', _grey(0.7), {'@', 'M'}),
  ]) {
    test('where it is light a $name picture is typed with '
        '${heaviest.join(' and ')}', () {
      final picture = _picture((_, _) => color);
      final bare = _printed(picture, inked: _none);

      expect({
        for (final (character, weight) in coverCharacters)
          if (weight == 800 &&
              _printed(
                picture,
                inked: (it) => it == (character, weight),
              ).unlike(bare).isNotEmpty)
            character,
      }, heaviest);
    });
  }

  test('one streak without heavy characters, two of them wide, runs down a '
      'light print', () {
    final picture = _picture((_, _) => _grey(0.9));

    final heavy = _printed(
      picture,
      inked: (character) => character.$2 == 800,
    ).unlike(_printed(picture, inked: _none));

    final inked = {for (final at in heavy) at.dx.floor()};
    final bare = [
      for (var x = 0; x < 248; x++)
        if (!inked.contains(x)) x,
    ];
    // The masks beside it, 6 pixels wide in cells of 4, reach into it.
    expect(bare, hasLength(6));
    expect(bare.last - bare.first, 5);
  });

  const strokes = ['|', '_', '-', '/', r'\'];
  for (final (where, isLight, stroke, others) in [
    ('right', (double u, double v) => u > 0.5, '|', ['_', '-', '/', r'\']),
    ('below', (double u, double v) => v > 0.5, '_', ['|', '-', '/', r'\']),
    ('above', (double u, double v) => v < 0.5, '-', ['|', '_', '/', r'\']),
    ('at the lower right', (double u, double v) => u + v > 1, '/', [r'\']),
    ('at the upper right', (double u, double v) => u > v, r'\', ['/']),
  ]) {
    test('an edge of a light part $where is typed with $stroke', () {
      final picture = _picture((u, v) => _grey(isLight(u, v) ? 0.9 : 0.2));
      final bare = _printed(picture, inked: _none);
      List<Offset> inkOf(String character) => _printed(
        picture,
        inked: (it) => it.$1 == character && it.$2 == 600,
      ).unlike(bare);

      expect(strokes, containsAll([stroke, ...others]));
      expect(inkOf(stroke).length, greaterThan(1000));
      for (final other in others) {
        expect(inkOf(other), isEmpty, reason: other);
      }
    });
  }
}

/// Whether [character] stands for a tone or an edge, and is not dirt or struck
/// between two others.
bool _isInItsCell(InkCharacter character) =>
    character.$2 != 400 && character.$2 != 700;

void _inkTests() {
  for (final (name, color, ink) in [
    ('grey', _grey(0.7), _inks.text),
    ('blue', const Color(0xFF3333FF), _inks.first),
    ('green', const Color(0xFF66FF33), _inks.first),
    ('red', const Color(0xFFFF6666), _inks.second),
    ('yellow', const Color(0xFFFFE633), _inks.second),
    // Half way from the text colour to the second ink.
    ('pale red', const Color(0xFFFFADAD), const Color(0xFFFFBF7F)),
  ]) {
    test('of two inks and the text colour a $name picture gets its own', () {
      final print = _printed(
        _picture((_, _) => color),
        drawing: printInTwoInks,
      );

      expect(colourDistance(print.most(), ink), lessThan(0.02));
    });
  }

  test('between the characters in two inks the print is clear', () {
    final print = _printed(
      _picture((_, _) => const Color(0xFFFF6666)),
      drawing: printInTwoInks,
      inked: _none,
    );

    expect(print.colours().toSet(), {_clear});
  });

  for (final (what, light, colours) in [
    ('a dark shade is left bare', 0.2, {_clear}),
    // White that covers six tenths of the paper.
    ('a middle shade is typed lightly', 0.5, {_clear, const Color(0x99999999)}),
  ]) {
    test('beside a light part $what in two inks', () {
      final print = _printed(
        _picture((u, _) => _grey(u < 0.5 ? light : 0.9)),
        drawing: printInTwoInks,
        inked: _isInItsCell,
        asDots: true,
      );

      expect(print.colours(_farFromTheLight).toSet(), colours);
    });
  }

  for (final (name, color, columns, rows) in [
    (
      'without colour stands in the middle of its cell',
      _grey(0.7),
      {1, 2},
      {2, 3},
    ),
    (
      'in an ink stands a little to the lower right',
      const Color(0xFFFF6666),
      {2, 3},
      {3, 4},
    ),
  ]) {
    test('of a print in two inks a character $name', () {
      _Print print(bool Function(InkCharacter character) inked) => _printed(
        _picture((_, _) => color),
        drawing: printInTwoInks,
        inked: inked,
        asDots: true,
      );
      // A cell is 4 pixels wide and, in the first rows, 6 high.
      final dots = print(
        _isInItsCell,
      ).unlike(print(_none)).where((at) => at.dy < 24);

      expect({for (final at in dots) at.dx.floor() % 4}, columns);
      expect({for (final at in dots) at.dy.floor() % 6}, rows);
    });
  }
}

void _contrastTests() {
  test('in two inks a soft edge, too, is typed with a stroke along it', () {
    final picture = _picture((u, _) => _grey(u < 0.5 ? 0.9 : 0.76));
    _Print print(bool Function(InkCharacter character) inked) =>
        _printed(picture, drawing: printInTwoInks, inked: inked);

    final strokes = print((it) => it == ('|', 600.0)).unlike(print(_none));

    expect(strokes.length, greaterThan(1000));
    // Its cell is beside the middle, and the masks reach out of it.
    for (final at in strokes) {
      expect(at.dx, closeTo(124, 6));
    }
  });

  test('in two inks a narrow line of a middle shade in the dark is typed more '
      'strongly than a wide part of it', () {
    List<double> strengthsIn(Rect area, bool Function(double u) isMiddle) => [
      for (final color in _printed(
        _picture(
          (u, _) => _grey(
            u > 0.75
                ? 0.9
                : isMiddle(u)
                ? 0.5
                : 0.2,
          ),
        ),
        drawing: printInTwoInks,
        inked: _isInItsCell,
        asDots: true,
      ).colours(area))
        if (color != _clear) color.r,
    ];

    // The line is the column of characters from 40 to 44.
    final line = strengthsIn(
      const Rect.fromLTWH(40, 0, 4, 248),
      (u) => u >= 40 / 248 && u < 44 / 248,
    );
    final wide = strengthsIn(_farFromTheLight, (_) => true);

    expect(line, isNotEmpty);
    expect(wide, isNotEmpty);
    expect(line.reduce(min), greaterThan(wide.reduce(max) + 0.15));
  });
}

/// A part of the left half whose surroundings are all in that half.
const _farFromTheLight = Rect.fromLTWH(0, 0, 80, 248);

void _cutTests() {
  Color quarters(double u, double v) => switch ((u < 0.5, v < 0.5)) {
    (true, true) => _red,
    (false, true) => _green,
    (true, false) => _blue,
    (false, false) => _grey(1),
  };

  for (final (shape, width, height, colourAt) in [
    ('square', 124, 124, quarters),
    // The sides, a quarter of the width each, are cut off.
    (
      'wide',
      248,
      124,
      (double u, double v) => u < 0.25 || u > 0.75 ? _grey(0) : quarters(u, v),
    ),
    (
      'tall and small',
      40,
      80,
      (double u, double v) => v < 0.25 || v > 0.75 ? _grey(0) : quarters(u, v),
    ),
  ]) {
    test('the middle of a $shape picture fills the print, the right way '
        'up', () {
      final print = _printed(_picture(colourAt, width: width, height: height));

      Color corner(double left, double top) =>
          print.most(Rect.fromLTWH(left, top, 80, 80));
      expect(_strongest(corner(4, 4)), 'red');
      expect(_strongest(corner(164, 4)), 'green');
      expect(_strongest(corner(4, 164)), 'blue');
      expect(_strongest(corner(164, 164)), 'all');
    });
  }
}

String _strongest(Color color) => switch (color) {
  Color(:final r, :final g, :final b) when r > 0.8 && g > 0.8 && b > 0.8 =>
    'all',
  Color(:final r, :final g, :final b) when r > g && r > b => 'red',
  Color(:final g, :final b) when g > b => 'green',
  _ => 'blue',
};
