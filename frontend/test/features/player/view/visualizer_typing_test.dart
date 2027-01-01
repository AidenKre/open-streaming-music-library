import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/player/view/visualizer_landscape.dart';
import 'package:frontend/features/player/view/visualizer_line.dart';
import 'package:frontend/features/player/view/visualizer_typing.dart';
import 'package:frontend/models/sound_levels.dart';
import 'package:frontend/ui/design/ink_marks.dart';

/// Keeps what is typed, in its order.
class _Typed extends InkCharacters {
  final marks = <String>[];

  @override
  void strike(
    Canvas canvas,
    String character,
    Offset at,
    double size,
    Color ink, {
    required FontWeight weight,
    double turn = 0,
  }) => marks.add(character);
}

/// What each line of one landscape has typed into it, front to back.
List<String> _linesWith(List<String> words) {
  const area = Size(338, 62);
  const size = LandscapeSize.compact;
  final cuts = landscapeCuts(
    const LevelBuffer.empty(),
    const Duration(seconds: 108),
    lines: size.lines,
    columns: 73,
  );
  return [
    for (final (place, cut) in cuts.indexed) _typed(cut, place, words, area),
  ];
}

String _typed(LandscapeCut cut, int place, List<String> words, Size area) {
  final characters = _Typed();
  addTearDown(characters.dispose);
  LandscapeTyping(
    characters,
    Canvas(PictureRecorder()),
    LandscapeLine(cut, LandscapeSize.compact, area),
    place: place,
    tick: 0,
    strayInk: const Color(0xFFFFFFFF),
    words: words,
  ).pass(const Color(0xFFFFFFFF));
  return characters.marks.join();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the words are those of the title and the artist, among codes', () {
    expect(
      landscapeWords('Night  Drive', 'Mira Velde'),
      containsAllInOrder(['NIGHT', 'DRIVE', 'MIRA', 'VELDE', 'NULL']),
    );
    expect(landscapeWords(null, null), contains('ERR'));
    expect(landscapeWords(' ', null), isNot(contains('')));
  });

  test('some of the far lines have a word typed into them, the front none', () {
    // No other mark is one of these letters.
    final lines = _linesWith(['ДЖДЖ']);
    final withWord = lines.where((line) => line.contains(RegExp('[ДЖ]')));

    expect(withWord.length, inInclusiveRange(2, 9));
    expect(withWord, contains(contains('ДЖД')));
    expect(lines.first, isNot(contains(RegExp('[ДЖ]'))));
  });
}
