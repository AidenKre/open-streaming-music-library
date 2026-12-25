/// [text] as the search tables hold it: a space between the characters of the
/// scripts that are written without spaces between words, so that each of them
/// is a word to the search. Text without such a character is not changed.
String indexedText(String text) => throw UnimplementedError();

/// Whether the search tables hold anything of [text]: they leave out every
/// sign and emoji.
bool holdsLetterOrDigit(String text) => throw UnimplementedError();
