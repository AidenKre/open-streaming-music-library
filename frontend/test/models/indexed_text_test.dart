import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/indexed_text.dart';

void main() {
  _spacedTests();
  _letterOrDigitTests();
}

void _spacedTests() {
  test('only the characters of a script without spaces between words are '
      'spaced, from their neighbours too', () {
    for (final (text, indexed) in [
      ('椎名林檎', '椎 名 林 檎'),
      ('ひらがな', 'ひ ら が な'),
      // The long vowel mark and the iteration mark belong to the word.
      ('クッキー', 'ク ッ キ ー'),
      ('佐々木', '佐 々 木'),
      ('ｱｰﾄ', 'ｱ ｰ ﾄ'),
      ('รัก', 'ร ั ก'),
      ('ຮັກ', 'ຮ ັ ກ'),
      ('ភូមិ', 'ភ ូ ម ិ'),
      // A character of two UTF-16 units stays whole.
      ('𠮷田', '𠮷 田'),
      ('Aimer 残響 B面2', 'Aimer 残 響 B 面 2'),
      ('Beyoncé &  Jay-Z ', 'Beyoncé &  Jay-Z '),
      ('소녀시대', '소녀시대'),
      ('Tuyết Кино !!!', 'Tuyết Кино !!!'),
      ('', ''),
    ]) {
      expect(indexedText(text), indexed, reason: text);
    }
  });
}

void _letterOrDigitTests() {
  test('a text of signs and emoji holds no letter or digit, and one letter of '
      'any script is enough', () {
    for (final text in ['!!!', '÷', '★ ☆', '😀', '+/-', '   ', '']) {
      expect(holdsLetterOrDigit(text), isFalse, reason: text);
    }
    for (final text in ['P!nk', '!!!1', '★é', '÷ 林', '٣']) {
      expect(holdsLetterOrDigit(text), isTrue, reason: text);
    }
  });
}
