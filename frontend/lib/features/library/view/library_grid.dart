import 'package:flutter/widgets.dart';

/// What stands in a [LibraryGrid].
enum LibraryTile {
  /// A cover with its words below it. On a wide layout a cover is 140 pixels
  /// wide, the first one 46 pixels from the left edge of the page, and as many
  /// stand beside each other as fit in its margins: 23 pixels apart, or closer
  /// where one more fits then, but no closer than 16. Otherwise they fill the
  /// width: two, or as many more as leave each cover 150 pixels.
  cover,

  /// The frame of an artist, for a wide layout: 376 pixels wide, the first one
  /// 48 pixels from the left edge of the page, and as many beside each other,
  /// 32 pixels apart, as fit in its margins. They are narrower where one more
  /// fits then, but no narrower than 360, and where not even one fits.
  artistCard,
}

/// Tiles in lines from the left, as a sliver with the margins of the page. The
/// tiles of a line begin at the same height, and a line is as high as its
/// highest tile.
///
/// Only the lines in and near the window are built, however many tiles there
/// are. A tile in view keeps its state, such as the keyboard focus, when others
/// come before it or the number of columns changes.
class LibraryGrid extends StatelessWidget {
  const LibraryGrid({
    super.key,
    required this.tile,
    required this.itemCount,
    required this.keyOf,
    required this.itemBuilder,
    required this.onNearEnd,
  });

  final LibraryTile tile;
  final int itemCount;

  /// The key of the tile at an index, which no other tile has.
  final Key Function(int index) keyOf;

  final Widget Function(int index) itemBuilder;

  /// Called once when one of the last lines is built, and again when there are
  /// more tiles and that happens anew. Null while no more tiles may follow; one
  /// that is given while such a line is there is called then.
  final VoidCallback? onNearEnd;

  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}
