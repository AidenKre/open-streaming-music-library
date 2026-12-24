/// How wide the parts of a wide album page are.
enum AlbumWideMeasures {
  roomy(
    cover: 336,
    besideCover: 74,
    right: 64,
    buttons: (play: 132, shuffle: 150, playNext: 136, queue: 120, gap: 14),
  ),

  /// For a page beside the docked queue, and one in a narrower window.
  narrow(
    cover: 236,
    besideCover: 38,
    right: 50,
    buttons: (play: 104, shuffle: 128, playNext: 120, queue: 100, gap: 9),
  );

  const AlbumWideMeasures({
    required this.cover,
    required this.besideCover,
    required this.right,
    required this.buttons,
  });

  /// Those for a page [width] pixels wide: the roomy ones where all buttons
  /// have room on one line.
  factory AlbumWideMeasures.of(double width) => width >= 1180 ? roomy : narrow;

  final double cover;

  /// Between the cover and what stands at its right.
  final double besideCover;

  /// The margin at the right end of the page.
  final double right;

  final ({
    double play,
    double shuffle,
    double playNext,
    double queue,
    double gap,
  })
  buttons;
}
