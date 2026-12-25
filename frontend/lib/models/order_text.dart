import 'package:unorm_dart/unorm_dart.dart' as unorm;

/// What the app orders [text] by, and compares it by for a suggestion: without
/// the white space around it, without accents and in any case. A leading "The "
/// is left out too with [withoutThe], but not when nothing else is there.
///
/// Indexes of the database store the results: a change of what this returns
/// needs a new schema version that builds them again (`REINDEX`).
String orderText(String text, {bool withoutThe = false}) {
  final trimmed = text.trim();
  final ordered = withoutThe ? trimmed.replaceFirst(_leadingThe, '') : trimmed;
  return withoutCase(withoutAccents(ordered));
}

/// [text] with each letter that is a letter plus accents as the letter alone.
/// The vowel signs and voicing marks of other scripts are no accents.
String withoutAccents(String text) => _beyondAscii.hasMatch(text)
    ? unorm.nfc(unorm.nfd(text).replaceAll(_accents, ''))
    : text;

/// [text] in lower case. The two small forms of the Greek sigma are one letter.
String withoutCase(String text) => text.toLowerCase().replaceAll('ς', 'σ');

final _leadingThe = RegExp(r'^the \s*', caseSensitive: false);
final _beyondAscii = RegExp(r'[^\x00-\x7F]');

/// The Unicode block of the accents of Latin, Greek and Cyrillic.
final _accents = RegExp(r'[\u0300-\u036F]+');
