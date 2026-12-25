/// Letters of a name that stand side by side: from [start] up to, not with,
/// [end], as places in the string.
typedef LetterRange = ({int start, int end});

/// Which letters of [name] the library search finds [searchText] by, in their
/// order and none of them twice: the first letters of words, whatever their
/// case and accents.
List<LetterRange> matchedLetters(String name, String searchText) =>
    throw UnimplementedError();
