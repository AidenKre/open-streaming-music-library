import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/order_text.dart';

void main() {
  _foldedTests();
  _keptTests();
  _leadingTheTests();
}

void _foldedTests() {
  test('accents, capital letters and the white space around a text do not '
      'count, in Latin, Cyrillic and Greek', () {
    for (final (text, expected) in [
      ('Édith Piaf', 'edith piaf'),
      // The same name with the accent as a character of its own.
      ('E\u0301dith Piaf', 'edith piaf'),
      ('\u00A0 Abba\t', 'abba'),
      ('Ề Ấ Ữ', 'e a u'),
      ('İstanbul', 'istanbul'),
      ('Ёлка КИНО', 'елка кино'),
      ('ΝΊΚΟΣ', 'νικοσ'),
      ('Νίκος', 'νικοσ'),
      ('', ''),
    ]) {
      expect(orderText(text), expected, reason: text);
    }
  });
}

void _keptTests() {
  test('vowel signs, voicing marks, syllables and letters of their own '
      'stay', () {
    for (final (text, expected) in [
      ('ที่นี่', 'ที่นี่'),
      ('हिन्दी', 'हिन्दी'),
      ('が', 'が'),
      ('한국', '한국'),
      ('Øystein', 'øystein'),
      ('Łódź', 'łodz'),
      ('Æ ß', 'æ ß'),
    ]) {
      expect(orderText(text), expected, reason: text);
    }
  });
}

void _leadingTheTests() {
  test('one leading "The" is left out where it is asked for, unless it is the '
      'whole name or another word', () {
    for (final (text, name, title) in [
      ('The Eagles', 'eagles', 'the eagles'),
      (' THE  Écoute', 'ecoute', 'the  ecoute'),
      ('The The', 'the', 'the the'),
      ('The ', 'the', 'the'),
      ('Theory', 'theory', 'theory'),
      ('Thé Dansant', 'the dansant', 'the dansant'),
      ('Into The Blue', 'into the blue', 'into the blue'),
    ]) {
      expect(orderText(text, withoutThe: true), name, reason: text);
      expect(orderText(text), title, reason: text);
    }
  });
}
