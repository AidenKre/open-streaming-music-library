/// Whether there is a place to go to in a track of [length], null while
/// unknown.
bool isSeekableLength(Duration? length) =>
    length != null && length > Duration.zero;

/// [position], or the nearer end of a track of [length]. A length that is
/// unknown or zero is no upper bound.
Duration positionWithin(Duration position, Duration? length) {
  if (position.isNegative) return Duration.zero;
  if (length == null || !isSeekableLength(length)) return position;
  return position > length ? length : position;
}
