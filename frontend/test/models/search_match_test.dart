import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/search_match.dart';
import 'package:frontend/repositories/browse_repository.dart';

import '../helpers/library_seed.dart';
import '../helpers/test_database.dart';

void main() {
  _wordTests();
  _accentTests();
  _signTests();
  _searchAgreementTest();
  _repeatTest();
}

/// [name] with the letters in brackets that [text] finds.
String _marked(String name, String text) {
  final marked = StringBuffer();
  var at = 0;
  for (final (:start, :end) in LetterMatcher(text).matchesIn(name)) {
    marked.write('${name.substring(at, start)}[${name.substring(start, end)}]');
    at = end;
  }
  return '$marked${name.substring(at)}';
}

void _expectMarked(List<(String text, String marked)> cases) {
  for (final (text, marked) in cases) {
    final name = marked.replaceAll(RegExp(r'[\[\]]'), '');
    expect(_marked(name, text), marked, reason: '"$text"');
  }
}

void _wordTests() {
  test('the first letters of a word match, wherever the word stands and '
      'whatever its case, but not letters inside a word', () {
    _expectMarked([
      ('mo', '[Mo]th Light'),
      ('LIGHT', 'Moth [Light]'),
      ('ght', 'Moth Light'),
      ('mothlight', 'Moth Light'),
      ('  moth  ', '[Moth], [moth] & [MOTH]s'),
      ('2', 'Side [2]3'),
      ('', 'Moth'),
    ]);
  });

  test('each of several words is marked by itself, in the order of the name, '
      'and letters that two of them match only once', () {
    _expectMarked([
      ('li mot', '[Mot]h [Li]ght'),
      ('moth choir', '[Moth] Light'),
      ('mo moth m', '[Moth] [Mo]on [M]en'),
    ]);
  });
}

void _repeatTest() {
  test('a name is looked through once, however often it is asked for', () {
    final matcher = LetterMatcher('mo');
    final first = matcher.matchesIn('Moth');
    expect(first, [(start: 0, end: 2)]);
    expect(matcher.matchesIn('Moth'), same(first));
    expect(matcher.matchesIn('Glow'), isEmpty);
  });
}

void _accentTests() {
  test('accents count neither in the text nor in the name, and a letter is '
      'marked with its accent', () {
    _expectMarked([
      ('beyoncé', '[Beyonce] Live'),
      ('beyonce', 'Live [Beyoncé]'),
      // An accent that is a character of its own, in the name and in the text.
      ('cafe', '[Cafe\u0301] Noir'),
      ('noir', 'Cafe\u0301 [Noir]'),
      ('cafe\u0301', '[Café] Noir'),
      ('caf', '[Caf]e\u0301'),
      // Two accents on one letter.
      ('tuyet', '[Tuyết]'),
    ]);
  });

  test('a letter that is no accented one stays another letter', () {
    _expectMarked([
      ('orsted', 'Ørsted'),
      ('и', 'йога'),
      ('ø', '[Ø]rsted'),
      ('οδος', '[ΟΔΟΣ]'),
      ('ΟΔΟΣ', '[οδος]'),
    ]);
  });
}

void _signTests() {
  test('a sign parts words: the words around it match only side by side, and '
      'the sign itself is not marked', () {
    _expectMarked([
      ('AC/DC', '[AC]/[DC] Live'),
      ('ac/dc', '[AC] [DC]'),
      ('ac/d', '[AC]/[D]C'),
      ('ac/dc', 'DC then AC'),
      ('ac/dc', 'ACE DC'),
      ('dc', 'AC/[DC]'),
      ("don't", "[Don]'[t] Stop"),
      ('moth &', '[Moth] & Co'),
    ]);
  });

  test('a text of signs alone is looked for as it stands', () {
    _expectMarked([
      ('!!!', 'Louden [!!!] Up'),
      ('÷', '[÷]'),
      ('?', 'Louden Up'),
    ]);
  });

  test('in a script without spaces each character starts a word, and a '
      'character of two units stays whole', () {
    _expectMarked([
      ('林檎', '椎名[林檎]'),
      ('名檎', '椎名林檎'),
      ('田', '𠮷[田]'),
      ('𠮷', 'B[𠮷]田'),
    ]);
  });
}

void _searchAgreementTest() {
  test('a title has marked letters exactly when the search finds it', () async {
    const titles = [
      'Moth Light', 'Behemoth', 'Beyoncé', 'Cafe\u0301 Noir', 'AC/DC', //
      'Dc Ac', 'Ørsted', 'йога', 'ΟΔΟΣ', 'Tuyết', '椎名林檎', 'İstanbul',
      "Don't Stop", '!!!', 'Louden Up!!!', 'ıssız', 'Straße', 'Ǻ', '٣ x²',
    ];
    const texts = [
      'moth', 'MO', 'light m', 'beyonce', 'café', 'ac/dc', 'dc ac', 'orsted', //
      'и', 'йога', 'ός', 'οδος', 'tuyet', '林檎', '檎林', 'istanbul', "don't",
      '!!!', '!', 'issiz', 'strasse', 'straße', 'a', '٣', 'x2', 'x', 'noir & c',
    ];
    final db = testDatabase();
    await seedLibrary(db, [
      for (final (n, title) in titles.indexed)
        SeedTrack(uuid: '$n', title: title, artistId: 1, artist: '~'),
    ]);
    final library = BrowseRepository(db);
    for (final text in texts) {
      final matcher = LetterMatcher(text);
      final found = await library
          .watchTrackRows(ListQuery(kind: MediaKind.tracks, searchText: text))
          .first;
      expect(
        {
          for (final title in titles)
            if (matcher.matchesIn(title).isNotEmpty) title,
        },
        {for (final track in found) track.title},
        reason: '"$text"',
      );
    }
  });
}
