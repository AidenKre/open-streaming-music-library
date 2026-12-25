import 'package:unorm_dart/unorm_dart.dart' as unorm;

/// A name as the server saves an artist's or an album's: in the one Unicode
/// form it keeps (NFC), without white space around it. Null when nothing is
/// left.
String? savedName(String? value) {
  final name = value == null ? '' : unorm.nfc(value).trim();
  return name.isEmpty ? null : name;
}

/// What the server compares two names by: [savedName] with A to Z in lower
/// case, and no other letter. Null when there is no name.
String? tagMatchKey(String? value) => savedName(
  value,
)?.replaceAllMapped(_asciiCapital, (letter) => letter[0]!.toLowerCase());

final _asciiCapital = RegExp('[A-Z]');
