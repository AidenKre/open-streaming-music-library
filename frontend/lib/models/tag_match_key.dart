/// A name as the server saves an artist's: in the one Unicode form it keeps
/// (NFC), without white space around it. Null when nothing is left.
String? savedName(String? value) => throw UnimplementedError();

/// What the server compares two names by: [savedName] with A to Z in lower
/// case, and no other letter. Null when there is no name.
String? tagMatchKey(String? value) => throw UnimplementedError();
