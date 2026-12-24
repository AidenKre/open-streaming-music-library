import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' show Color;

import 'character_masks.dart';
import 'cover_print_job.dart';
import 'ink_marks.dart';
import 'noise.dart';
import 'press.dart';

/// Every character a cover is printed with.
final coverCharacters = <InkCharacter>{
  for (final (_, screen) in [..._greyScreens, ..._coolScreens, ..._warmScreens])
    ...screen.lightToHeavy(),
  for (final stroke in const ['|', '_', '-', '/', r'\']) _strokeOf(stroke),
  _extraInk,
  for (final speck in _dirt.split('')) _speckOf(speck),
};

/// The characters for a part without much colour, for a green or blue one and
/// for a red or yellow one: those of the first whose share of the noise from 0
/// to 1 is not passed yet, so that they change from region to region.
const _greyScreens = <(double, ToneCharacters)>[
  (0.36, .round),
  (0.7, .toner),
  (1, .heavy),
];
const _coolScreens = <(double, ToneCharacters)>[(0.5, .lined), (1, .ticked)];
const _warmScreens = <(double, ToneCharacters)>[
  (0.5, .hatched),
  (1, .hatchedBack),
];

InkCharacter _strokeOf(String character) => (character, 600);

/// Struck between the heaviest characters.
const InkCharacter _extraInk = ('#', 700);

const _dirt = ".,'`:";

InkCharacter _speckOf(String character) => (character, 400);

/// Prints the picture of [job] as a photocopy in typed characters: the tone of
/// a place picks the character, edges get strokes along them, and each
/// character has the full colour of the picture there, over a faint wash of it.
Uint8List printInFullColour(CoverPrintJob job) => _print(job, _fullColour);

/// Prints the picture of [job] as [printInFullColour] does, but in its inks on
/// the bare paper, with more contrast: dark shades are left out. What is not
/// typed in the text colour lies a little to the lower right.
Uint8List printInTwoInks(CoverPrintJob job) => _print(job, _twoInks);

Uint8List _print(CoverPrintJob job, _Process process) {
  final cells = _Cells(job, process);
  final sheet = _Sheet(job, cells);
  _type(sheet, cells, _tonesOf(cells), job.seed);
  return sheet.inked();
}

/// What the ways to print a cover differ in.
class _Process {
  const _Process({
    required this.inkOf,
    required this.strongestShare,
    required this.black,
    required this.plainShare,
    required this.detailShare,
    required this.toneCurve,
    required this.edge,
    required this.faintest,
    required this.strengthCurve,
    required this.wash,
    required this.keepsShades,
    required this.inkShift,
  });

  /// The colour that a cell is typed in.
  final Color Function(_CellColour cell, CoverInks inks) inkOf;

  /// How much the strongest of red, green and blue counts for the light of a
  /// cell; the rest is its luminance.
  final double strongestShare;

  /// How much lighter than the dark end of the picture a cell without ink is.
  final double black;

  /// How much the light of a cell counts for its tone, and how much that it
  /// stands out from its surroundings.
  final double plainShare;
  final double detailShare;

  /// The exponent of the tones; above 1 it makes the middle ones lighter.
  final double toneCurve;

  /// From which difference between the tones beside it a cell gets a stroke.
  final double edge;

  /// The strength of the ink where there is almost no tone, and the exponent
  /// with which it grows to 1 from there.
  final double faintest;
  final double strengthCurve;

  /// The strength of the wash under the characters; 0 for none.
  final double wash;

  /// Whether a cell that is not black always gets a character.
  final bool keepsShades;

  /// How far a cell with colour is typed out of its place, in parts of a cell.
  final (double, double) inkShift;
}

const _fullColour = _Process(
  inkOf: _ownColour,
  strongestShare: 0.3,
  black: 0,
  plainShare: 0.9,
  detailShare: 0.6,
  toneCurve: 1.05,
  edge: 0.5,
  faintest: 0.55,
  strengthCurve: 0.7,
  wash: 0.32,
  keepsShades: true,
  inkShift: (0, 0),
);

const _twoInks = _Process(
  inkOf: _nearestInk,
  strongestShare: 0.4,
  black: 0.03,
  plainShare: 0.8,
  detailShare: 1.35,
  toneCurve: 1.4,
  edge: 0.42,
  faintest: 0.34,
  strengthCurve: 0.8,
  wash: 0,
  keepsShades: false,
  inkShift: (0.25, 0.1),
);

/// The colour of the picture in a cell, its parts from 0 to 1. The [tint] is
/// how much colour that is, from 0 to 1, and it [isCool] where it is green or
/// blue rather than red or yellow.
typedef _CellColour = ({
  double r,
  double g,
  double b,
  double tint,
  bool isCool,
});

/// The colour itself, lifted, so that a thin character still shows it.
Color _ownColour(_CellColour cell, CoverInks _) {
  double lifted(double part) => 1 - pow(1 - part, 1.5).toDouble();
  return Color.from(
    alpha: 1,
    red: lifted(cell.r),
    green: lifted(cell.g),
    blue: lifted(cell.b),
  );
}

Color _nearestInk(_CellColour cell, CoverInks inks) => Color.lerp(
  inks.text,
  cell.isCool ? inks.first : inks.second,
  min(1, cell.tint * 1.25),
)!;

/// The picture in one cell for each character, row by row.
class _Cells {
  _Cells(CoverPrintJob job, this.process)
    : columns = job.size.columns,
      rows = max(1, (job.size.columns / 1.5).round()) {
    final read = _PictureReader(job.picture);
    for (var row = 0; row < rows; row++) {
      for (var column = 0; column < columns; column++) {
        final cell = row * columns + column;
        _fill(cell, read.cell(this, column, row), job.inks);
      }
    }
  }

  final _Process process;

  final int columns;

  /// A character is one and a half times as high as it is wide.
  final int rows;

  /// The colour of the ink, three parts from 0 to 255 for each cell.
  late final inks = Float32List(columns * rows * 3);

  /// How light a cell is, from 0 to 1.
  late final light = Float32List(columns * rows);

  /// How much colour a cell has, from 0 to 1.
  late final tint = Float32List(columns * rows);

  bool hasColour(int cell) => tint[cell] >= 0.3;

  /// Whether a cell is green or blue rather than red or yellow.
  late final isCool = List.filled(columns * rows, false);

  void _fill(int cell, (double, double, double) colour, CoverInks jobInks) {
    final (r, g, b) = colour;
    final strongest = max(r, max(g, b));
    final weakest = min(r, min(g, b));
    final share = process.strongestShare;
    light[cell] =
        (1 - share) * (0.2126 * r + 0.7152 * g + 0.0722 * b) +
        share * strongest;
    final saturation = strongest <= 0.02
        ? 0.0
        : (strongest - weakest) / strongest;
    tint[cell] = ((saturation - 0.16) / 0.4).clamp(0, 1);
    isCool[cell] = b >= r || g - r > 0.04;
    final ink = process.inkOf((
      r: r,
      g: g,
      b: b,
      tint: tint[cell],
      isCool: isCool[cell],
    ), jobInks);
    for (final (part, value) in [ink.r, ink.g, ink.b].indexed) {
      inks[cell * 3 + part] = 255 * value;
    }
  }
}

/// Reads the colours in the middle square of a picture.
class _PictureReader {
  _PictureReader(this._picture)
    : _side = min(_picture.width, _picture.height),
      _left = (_picture.width - _picture.height).clamp(0, 1 << 30) ~/ 2,
      _top = (_picture.height - _picture.width).clamp(0, 1 << 30) ~/ 2;

  final PicturePixels _picture;
  final int _side;
  final int _left;
  final int _top;

  /// The mean of six places in the cell at [column] and [row], from 0 to 1.
  (double, double, double) cell(_Cells cells, int column, int row) {
    var (r, g, b) = (0.0, 0.0, 0.0);
    for (var down = 0; down < 3; down++) {
      for (var across = 0; across < 2; across++) {
        final place = _at(
          (column + 0.25 + across * 0.5) / cells.columns,
          (row + (down + 0.5) / 3) / cells.rows,
        );
        r += place.$1;
        g += place.$2;
        b += place.$3;
      }
    }
    return (r / 6, g / 6, b / 6);
  }

  /// The colour at [u] and [v], parts of the square, between its four pixels.
  (double, double, double) _at(double u, double v) {
    final x = (u * _side - 0.5).clamp(0.0, _side - 1.0);
    final y = (v * _side - 0.5).clamp(0.0, _side - 1.0);
    final (left, top) = (x.floor(), y.floor());
    final right = min(left + 1, _side - 1);
    final bottom = min(top + 1, _side - 1);

    double part(int offset) {
      double pixel(int x, int y) => _picture
          .rgba[((_top + y) * _picture.width + _left + x) * 4 + offset]
          .toDouble();
      double across(int y) =>
          pixel(left, y) + (pixel(right, y) - pixel(left, y)) * (x - left);
      return (across(top) + (across(bottom) - across(top)) * (y - top)) / 255;
    }

    return (part(0), part(1), part(2));
  }
}

/// How heavy each cell is printed, from 0 to 1: its light, stretched between
/// the dark and the light end of the picture, with what stands out from its
/// surroundings lifted.
Float32List _tonesOf(_Cells cells) {
  final _Cells(:columns, :rows, :light, :process) = cells;
  final sorted = Float32List.fromList(light)..sort();
  final darkEnd = min(sorted[(sorted.length * 0.05).floor()], 0.12);
  final dark = darkEnd + process.black;
  final bright = max(sorted[(sorted.length * 0.97).floor()], 0.42);
  final reach = (columns / 7).round().clamp(2, 12);
  final around = _Means(
    cells,
    across: reach,
    down: (reach * 0.75).round().clamp(1, 9),
  );

  final tones = Float32List(columns * rows);
  for (var row = 0; row < rows; row++) {
    for (var column = 0; column < columns; column++) {
      final cell = row * columns + column;
      final plain = (light[cell] - dark) / (bright - dark);
      final detail = (light[cell] - around.at(column, row)) / (bright - dark);
      final tone =
          plain.clamp(0, 1) * process.plainShare + detail * process.detailShare;
      tones[cell] = pow(tone.clamp(0, 1), process.toneCurve).toDouble();
    }
  }
  return tones;
}

/// The mean light of the cells around each, up to [across] and [down] away.
class _Means {
  _Means(this._cells, {required this.across, required this.down}) {
    final _Cells(:columns, :rows, :light) = _cells;
    for (var row = 0; row < rows; row++) {
      var line = 0.0;
      for (var column = 0; column < columns; column++) {
        line += light[row * columns + column];
        _sums[_corner(column + 1, row + 1)] =
            _sums[_corner(column + 1, row)] + line;
      }
    }
  }

  final _Cells _cells;
  final int across;
  final int down;

  /// The light of all cells above and to the left of each corner.
  late final _sums = Float64List((_cells.columns + 1) * (_cells.rows + 1));

  int _corner(int column, int row) => row * (_cells.columns + 1) + column;

  double at(int column, int row) {
    final left = max(0, column - across);
    final right = min(_cells.columns, column + across + 1);
    final top = max(0, row - down);
    final bottom = min(_cells.rows, row + down + 1);
    final sum =
        _sums[_corner(right, bottom)] -
        _sums[_corner(left, bottom)] -
        _sums[_corner(right, top)] +
        _sums[_corner(left, top)];
    return sum / ((right - left) * (bottom - top));
  }
}

/// Types a character in each cell, picked by its tone, its colour and [seed].
void _type(_Sheet sheet, _Cells cells, Float32List tones, int seed) {
  final _Cells(:columns, :rows, :light, :process) = cells;
  final _Process(:faintest, :strengthCurve) = process;
  // The drum dropped the toner down this column and the next.
  final streak = 2 + (noiseAt(seed, 3, 9) * (columns - 4)).floor();
  for (var row = 0; row < rows; row++) {
    for (var column = 0; column < columns; column++) {
      final cell = row * columns + column;
      var tone = tones[cell] + (noiseAt(column, row, seed) - 0.5) * 0.1;
      if (column == streak || column == streak + 1) {
        tone -= 0.22 + 0.2 * noiseAt(row, seed, 4);
      }
      if (process.keepsShades && light[cell] > 0.1) {
        tone = max(tone, 0.1);
      } else if (tone < 0.07) {
        _soil(sheet, column, row, seed);
        continue;
      }
      final step = (min(tone, 0.999) * 8).floor();
      final character =
          _edgeAt(cells, tones, column, row, step) ??
          _screenOf(cells, column, row, seed).at(tone);
      final strength =
          faintest + (1 - faintest) * pow((step + 1) / 8, strengthCurve);
      sheet.strike(
        character,
        column,
        row,
        (strength * 10).round() / 10,
        shift: cells.hasColour(cell) ? process.inkShift : (0, 0),
      );
      if (step == 7 && noiseAt(column, row, 5) < 0.6) {
        sheet.strike(_extraInk, column, row, 0.55, shift: const (0.5, 0.1));
      }
    }
  }
}

/// Leaves a speck in some of the black cells, so that the cover keeps its
/// square.
void _soil(_Sheet sheet, int column, int row, int seed) {
  if (noiseAt(column, row, seed + 50) >= 0.16) return;
  final speck = pickCharacter(_dirt, noiseAt(column, row, 51));
  sheet.strike(_speckOf(speck), column, row, 0.2);
}

ToneCharacters _screenOf(_Cells cells, int column, int row, int seed) {
  final cell = row * cells.columns + column;
  final screens = !cells.hasColour(cell)
      ? _greyScreens
      : cells.isCool[cell]
      ? _coolScreens
      : _warmScreens;
  final region = smoothNoiseAt(column / 10 + seed * 3.1, row / 7, 40 + seed);
  return screens.firstWhere((screen) => region < screen.$1).$2;
}

/// The stroke along the edge at [column] and [row], null where there is none.
InkCharacter? _edgeAt(
  _Cells cells,
  Float32List tones,
  int column,
  int row,
  int step,
) {
  double tone(int column, int row) =>
      tones[row.clamp(0, cells.rows - 1) * cells.columns +
          column.clamp(0, cells.columns - 1)];
  final across = tone(column + 1, row) - tone(column - 1, row);
  final down = tone(column, row + 1) - tone(column, row - 1);
  if (step == 7 || sqrt(across * across + down * down) <= cells.process.edge) {
    return null;
  }
  if (noiseAt(column, row, 77) >= 0.85) return null;
  if (across.abs() > 2.2 * down.abs()) return _strokeOf('|');
  if (down.abs() > 2.2 * across.abs()) return _strokeOf(down > 0 ? '_' : '-');
  return _strokeOf(across * down > 0 ? '/' : r'\');
}

/// The print as it is made: how much ink lies on each pixel.
class _Sheet {
  _Sheet(this._job, this._cells);

  final CoverPrintJob _job;
  final _Cells _cells;
  late final int _side = _job.size.width;
  late final double _cellWidth = _side / _cells.columns;
  late final double _cellHeight = _side / _cells.rows;
  late final _ink = Uint8List(_side * _side);
  late final _paper = [
    for (final part in [_job.paper.r, _job.paper.g, _job.paper.b]) part * 255,
  ];

  /// Prints [character] in the middle of a cell, with [strength] from 0 to 1.
  /// [shift] moves it by parts of the cell.
  void strike(
    InkCharacter character,
    int column,
    int row,
    double strength, {
    (double, double) shift = const (0, 0),
  }) {
    final CharacterMasks(:width, :height, :ink) = _job.masks;
    final start = _job.masks.startOf(character);
    final (right, down) = shift;
    final top = ((row + 0.5 + down) * _cellHeight).round() - height ~/ 2;
    // Between two pixels a part of the ink goes to each, for the characters of
    // a row would else stand unevenly.
    final from = (column + 0.5 + right) * _cellWidth - width / 2;
    final left = from.floor();
    final onNext = from - left;
    for (var y = max(0, -top); y < min(height, _side - top); y++) {
      final line = start + y * width;
      for (var x = max(0, -left); x < min(width + 1, _side - left); x++) {
        final own = x < width ? ink[line + x] : 0;
        final before = x > 0 ? ink[line + x - 1] : 0;
        if (own == 0 && before == 0) continue;
        final mask = own + (before - own) * onNext;
        final at = (top + y) * _side + left + x;
        _ink[at] += ((255 - _ink[at]) * mask * strength / 255).round();
      }
    }
  }

  /// The pixels of the print: the paper, on it a faint wash of the colour of
  /// each cell, and on that the ink, which has the colour of the cell it lies
  /// in.
  Uint8List inked() {
    final pixels = Uint8List(_side * _side * 4)
      ..fillRange(0, _side * _side * 4, 255);
    for (var row = 0; row < _cells.rows; row++) {
      for (var column = 0; column < _cells.columns; column++) {
        _colour(pixels, column, row);
      }
    }
    return pixels;
  }

  void _colour(Uint8List pixels, int column, int row) {
    final cell = row * _cells.columns + column;
    final wash = _cells.light[cell] < 0.03
        ? 0.0
        : _cells.process.wash *
              (0.6 + 0.4 * noiseAt(column ~/ 3, row ~/ 2, _job.seed + 9));
    final ink = Float32List.sublistView(_cells.inks, cell * 3, cell * 3 + 3);
    final ground = Float32List(3);
    for (final (part, paper) in _paper.indexed) {
      ground[part] = paper + (ink[part] - paper) * wash;
    }
    final right = ((column + 1) * _cellWidth).round();
    final bottom = ((row + 1) * _cellHeight).round();
    for (var y = (row * _cellHeight).round(); y < bottom; y++) {
      for (var x = (column * _cellWidth).round(); x < right; x++) {
        final at = y * _side + x;
        final share = _ink[at] / 255;
        for (var part = 0; part < 3; part++) {
          pixels[at * 4 + part] =
              (ground[part] + (ink[part] - ground[part]) * share).round();
        }
      }
    }
  }
}
