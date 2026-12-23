/// Whether there is a place to go to in a track of [length], null while
/// unknown.
bool isSeekableLength(Duration? length) =>
    length != null && length > Duration.zero;
