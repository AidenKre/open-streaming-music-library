/// [text] as the search tables hold it: a space between the characters of the
/// scripts that are written without spaces between words, so that each of them
/// is a word to the search. Text without such a character is not changed.
String indexedText(String text) =>
    _unspaced.hasMatch(text) ? text.replaceAll(_besideUnspaced, ' ') : text;

/// Whether the search tables hold anything of [text]: they leave out every
/// sign and emoji.
bool holdsLetterOrDigit(String text) => _letterOrDigit.hasMatch(text);

/// A character of these scripts. Unicode counts the two long vowel marks and
/// the closing mark of Japanese to no script of their own.
const _unspacedCharacter =
    r'[\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}'
    r'\p{Script=Thai}\p{Script=Lao}\p{Script=Khmer}\u30FC\uFF70\u3006]';

final _unspaced = RegExp(_unspacedCharacter, unicode: true);

/// The place between such a character and a neighbour that is no white space.
final _besideUnspaced = RegExp(
  '(?<=$_unspacedCharacter)(?=\\S)|(?<=\\S)(?=$_unspacedCharacter)',
  unicode: true,
);

final _letterOrDigit = RegExp(r'[\p{L}\p{N}]', unicode: true);
