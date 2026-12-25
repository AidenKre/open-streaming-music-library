/// Where a frame has a place for the queue, whether it is open or not.
enum QueuePlace {
  /// In a tab of its own: the frame is below the wide class.
  tab,

  /// Docked beside the page.
  docked,

  /// Nowhere: the frame is wide, but a page beside the queue would be too
  /// narrow.
  none;

  /// The place in a frame of [width], of which the page has to leave the safe
  /// area of [leftInset] free.
  factory QueuePlace.of(
    double width, {
    required bool isWide,
    required double leftInset,
  }) => switch (width - dockedWidth - leftInset) {
    _ when !isWide => tab,
    >= _leastPageWidth => docked,
    _ => none,
  };

  /// How wide the docked queue is.
  static const dockedWidth = 414.0;

  static const _leastPageWidth = 760.0;
}
