import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/font_file.dart';
import 'drawn_characters.dart';

TextStyle _style(OsmlType step) => OsmlTokens.dark.type(step);

Future<List<FontFile>> _filesOf(OsmlType step) =>
    fontFilesOf(_style(step).fontFamily!);

/// The width of a letter in [step]'s typeface, as a part of the type size.
/// Every letter of a typeface is equally wide.
double _letterWidth(OsmlType step) => switch (step) {
  .label || .detail || .body || .title || .artistPlayer => 0.632,
  .headingCompact ||
  .heading ||
  .displaySmall ||
  .displayEmptyCompact ||
  .displayCompact ||
  .displayChoiceList ||
  .display ||
  .displayEmpty ||
  .displayLarge ||
  .displayPlayer => 0.6,
};

/// How wide the letters of a text are in the approved drawing, without the
/// offset of the second print.
const _drawnWidths = [
  (step: OsmlType.body, words: 'iiiiiWWWWW', width: 90.0),
  (step: OsmlType.headingCompact, words: 'RECENTLY PLAYED', width: 119.9),
  (step: OsmlType.heading, words: 'RECENTLY PLAYED', width: 146.5),
  (step: OsmlType.displaySmall, words: 'SALT AND SIGNAL', width: 186.5),
  (step: OsmlType.displayEmptyCompact, words: 'NO MUSIC YET', width: 159.8),
  (step: OsmlType.displayCompact, words: 'LIBRARY', width: 99.5),
  (step: OsmlType.displayChoiceList, words: 'DOWNLOAD QUALITY', width: 255.7),
  (step: OsmlType.display, words: 'NIGHT DRIVE', width: 185.6),
  (step: OsmlType.displayEmpty, words: 'NO MUSIC YET', width: 266.4),
  (step: OsmlType.displayLarge, words: 'SALT AND SIGNAL', width: 359.6),
  (step: OsmlType.displayPlayer, words: 'NIGHT DRIVE', width: 302.8),
];

double _widthOf(String text, TextStyle style) {
  final painter = _laidOut(text, style);
  addTearDown(painter.dispose);
  return painter.width;
}

TextPainter _laidOut(String text, TextStyle style) => TextPainter(
  text: TextSpan(text: text, style: style),
  textDirection: TextDirection.ltr,
)..layout();

/// The pixels of a word painted in [style].
Future<Uint8List> _painted(TextStyle style) async {
  final painter = _laidOut('Album', style);
  final recorder = ui.PictureRecorder();
  painter.paint(Canvas(recorder), Offset.zero);
  painter.dispose();
  final picture = recorder.endRecording();
  final image = await picture.toImage(80, 30);
  picture.dispose();
  final data = await image.toByteData();
  image.dispose();
  return data!.buffer.asUint8List();
}

/// [style] at [weight] on the weight axis of its variable font.
TextStyle _onAxis(TextStyle style, double weight) => style.copyWith(
  fontWeight: FontWeight.w400,
  fontVariations: [FontVariation.weight(weight)],
);

void main() {
  setUpAll(loadAppFonts);

  _characterTests();
  _widthTests();
  _weightTests();
}

void _characterTests() {
  for (final (:what, :step, :characters) in drawnCharacters) {
    test('the typeface of $what has every character of them', () async {
      final files = await _filesOf(step);

      expect(files, isNotEmpty);
      for (final file in files) {
        final missing = characters.runes.toSet().difference(file.characters);
        expect(String.fromCharCodes(missing), isEmpty);
      }
    });
  }

  test('the text typeface has √ for a tick and has no ✓', () async {
    final file = (await _filesOf(.body)).single;

    expect(file.characters, contains(0x221A));
    expect(file.characters, isNot(contains(0x2713)));
  });
}

void _widthTests() {
  test('ten letters of the body step are 0.632 of its size wide each', () {
    expect(_widthOf('iiiiiWWWWW', _style(.body)), closeTo(89.997, 0.1));
  });

  test('each step is set in its typeface', () {
    for (final step in OsmlType.values) {
      final style = _style(step);
      final letters = _widthOf('iiiiiWWWWW', style) / 10;

      expect(
        letters / style.fontSize!,
        closeTo(_letterWidth(step), 0.001),
        reason: step.name,
      );
    }
  });

  test('a text at the horizontal scale of its typeface is as wide as it is '
      'drawn', () {
    for (final (:step, :words, :width) in _drawnWidths) {
      expect(
        _widthOf(words, _style(step)) * OsmlTokens.dark.horizontalScale(step),
        closeTo(width, 0.1),
        reason: step.name,
      );
    }
  });
}

void _weightTests() {
  test('each step has a font file that draws its weight', () async {
    for (final step in OsmlType.values) {
      final weight = _style(step).fontWeight!.value;

      expect(
        (await _filesOf(step)).any((file) => file.hasWeight(weight)),
        isTrue,
        reason: step.name,
      );
    }
  });

  for (final step in [OsmlType.label, OsmlType.title]) {
    test('the ${step.name} step is painted at 700 on the weight axis, not as '
        'thickened regular letters', () async {
      final style = _style(step);
      final painted = await _painted(style);

      expect(painted, await _painted(_onAxis(style, 700)));
      expect(painted, isNot(await _painted(_onAxis(style, 400))));
    });
  }
}
