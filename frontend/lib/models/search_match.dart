import 'package:frontend/models/indexed_text.dart';
import 'package:frontend/models/tag_match_key.dart';
import 'package:unorm_dart/unorm_dart.dart' as unorm;

/// Letters of a name that stand side by side: from [start] up to, not with,
/// [end], as places in the string.
typedef LetterRange = ({int start, int end});

/// Finds the letters of names that the library search finds a text by.
class LetterMatcher {
  LetterMatcher(String searchText) : _searchText = searchText;

  final String _searchText;
  final _found = <String, List<LetterRange>>{};

  /// Those of [name], in their order and none of them twice: the first letters
  /// of words, whatever their case and accents. It looks through a name once,
  /// however often it is asked.
  List<LetterRange> matchesIn(String name) =>
      _found[name] ??= List.unmodifiable(_matchedLetters(name, _searchText));
}

List<LetterRange> _matchedLetters(String name, String searchText) {
  final asked = savedName(searchText);
  if (asked == null) return const [];
  if (!holdsLetterOrDigit(asked)) {
    return _joined([
      for (final match in asked.allMatches(name))
        (start: match.start, end: match.end),
    ]);
  }
  final words = _wordsOf(name);
  return _joined([
    for (final term in asked.split(_spaces))
      ..._startsOf([
        for (final word in _wordsOf(term))
          [for (final letter in word) letter.folded],
      ], words),
  ]);
}

/// A letter with its accents, and what the search compares it by.
typedef _Letter = ({String folded, int start, int end});

/// The words of [text] as the search tables part it: a sign parts words, and in
/// a script without spaces each character is one.
List<List<_Letter>> _wordsOf(String text) {
  final words = <List<_Letter>>[];
  var isInWord = false;
  var previous = '';
  var start = 0;
  for (final rune in text.runes) {
    final character = String.fromCharCode(rune);
    final end = start + character.length;
    if (isInWord && _accent.hasMatch(character)) {
      final (:folded, start: letterStart, end: _) = words.last.removeLast();
      words.last.add((folded: folded, start: letterStart, end: end));
    } else if (_wordCharacter.hasMatch(character)) {
      final beside = '$previous$character';
      if (!isInWord || indexedText(beside) != beside) words.add([]);
      words.last.add((folded: _folded(character), start: start, end: end));
      isInWord = true;
      previous = character;
    } else {
      isInWord = false;
    }
    start = end;
  }
  return words;
}

/// Where [asked] stands in [words], one after the other; of the last one the
/// first letters are enough.
Iterable<LetterRange> _startsOf(
  List<List<String>> asked,
  List<List<_Letter>> words,
) sync* {
  if (asked.isEmpty) return;
  for (var first = 0; first + asked.length <= words.length; first++) {
    final found = words.sublist(first, first + asked.length);
    final isMatch = asked.indexed.every((word) {
      final (place, letters) = word;
      final isLast = place == asked.length - 1;
      final own = found[place];
      return (isLast
              ? own.length >= letters.length
              : own.length == letters.length) &&
          letters.indexed.every((letter) => own[letter.$1].folded == letter.$2);
    });
    if (!isMatch) continue;
    for (final (place, letters) in asked.indexed) {
      final own = found[place];
      yield (start: own.first.start, end: own[letters.length - 1].end);
    }
  }
}

/// [ranges] in their order, those that meet as one.
List<LetterRange> _joined(List<LetterRange> ranges) {
  final joined = <LetterRange>[];
  for (final range in ranges..sort((a, b) => a.start.compareTo(b.start))) {
    if (joined.isEmpty || range.start > joined.last.end) {
      joined.add(range);
    } else if (range.end > joined.last.end) {
      joined.last = (start: joined.last.start, end: range.end);
    }
  }
  return joined;
}

/// As the tokenizer of the search tables does it, only a Latin letter loses its
/// accents.
String _folded(String character) {
  final base = unorm.nfd(character)[0];
  if (_latinLetter.hasMatch(base)) return base.toLowerCase();
  final lower = character.toLowerCase();
  return lower == 'ς' ? 'σ' : lower;
}

final _spaces = RegExp(r'\s+');
final _latinLetter = RegExp('[A-Za-z]');

/// What that tokenizer builds words of.
final _wordCharacter = RegExp(r'[\p{L}\p{N}\p{Co}]', unicode: true);

/// The accents that it leaves out of a word; any other parts it.
final _accent = RegExp(
  r'[\u0300-\u0304\u0306-\u030C\u030F\u0311\u031B\u0323-\u0328'
  r'\u032D\u032E\u0330\u0331]',
);
