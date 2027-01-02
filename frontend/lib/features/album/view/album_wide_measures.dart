/// How wide the parts of a wide album page are.
enum AlbumWideMeasures {
  roomy(cover: 336, besideCover: 74, right: 64, playNext: 136, queue: 120),

  /// For a page beside the docked queue, and one in a narrower window. A page
  /// of the medium class has the cover and the gap beside it too.
  narrow(cover: 236, besideCover: 38, right: 50, playNext: 120, queue: 100);

  const AlbumWideMeasures({
    required this.cover,
    required this.besideCover,
    required this.right,
    required this.playNext,
    required this.queue,
  });

  /// Those for a page [width] pixels wide: the roomy ones where all buttons
  /// have room on one line.
  factory AlbumWideMeasures.of(double width) => width >= 1180 ? roomy : narrow;

  final double cover;

  /// Between the cover and what stands at its right.
  final double besideCover;

  /// The margin at the right end of the page.
  final double right;

  /// How wide 'Play next' and '+ Queue' are where they have the room.
  final double playNext;
  final double queue;
}
