/// Whether there is a place to go to in a track of [length], null while
/// unknown.
bool isSeekableLength(Duration? length) =>
    length != null && length > Duration.zero;

/// How much of a track of [length] lies before [position], 1 for all of it.
/// Null without a length to measure it by.
double? partOfTrack(Duration position, Duration? length) =>
    length == null || !isSeekableLength(length)
    ? null
    : position.inMicroseconds / length.inMicroseconds;

/// [position], or the nearer end of a track of [length]. A length that is
/// unknown or zero is no upper bound.
Duration positionWithin(Duration position, Duration? length) {
  if (position.isNegative) return Duration.zero;
  if (length == null || !isSeekableLength(length)) return position;
  return position > length ? length : position;
}
