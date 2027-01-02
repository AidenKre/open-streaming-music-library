import 'package:frontend/ui/design/tokens.dart';

/// The left margin of what stands below the head.
const artistWideLeft = 64.0;

/// Where the parts of the wide overview stand, from the edges of the page.
enum ArtistWideMeasures {
  roomy(
    pictureLeft: 80,
    pictureTop: 72,
    picture: 180,
    textLeft: 290,
    nameStep: .displayLarge,
    tracksLeft: 690,
    right: 64,
    singleWidth: 276,
    aboveTotals: 0,
    hasAlbumColumn: true,
  ),

  /// For a page beside the docked queue, and one in a narrower window.
  narrow(
    pictureLeft: 60,
    pictureTop: 96,
    picture: 132,
    textLeft: 216,
    nameStep: .display,
    tracksLeft: 492,
    right: 24,
    singleWidth: 236,
    aboveTotals: 6.5,
    hasAlbumColumn: false,
  );

  const ArtistWideMeasures({
    required this.pictureLeft,
    required this.pictureTop,
    required this.picture,
    required this.textLeft,
    required this.nameStep,
    required this.tracksLeft,
    required this.right,
    required this.singleWidth,
    required this.aboveTotals,
    required this.hasAlbumColumn,
  });

  /// Those for a page [width] pixels wide.
  factory ArtistWideMeasures.of(double width) => width >= 1100 ? roomy : narrow;

  final double pictureLeft;
  final double pictureTop;
  final double picture;
  final double textLeft;
  final OsmlType nameStep;
  final double tracksLeft;
  final double right;
  final double singleWidth;

  /// Below the name.
  final double aboveTotals;

  /// Whether the tracks have room for the names of their albums.
  final bool hasAlbumColumn;
}
