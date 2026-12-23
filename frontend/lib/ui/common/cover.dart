import 'package:flutter/widgets.dart';

/// What a [Cover] is cut to: [square] for a track and an album, [round] for an
/// artist.
enum CoverShape { square, round }

/// The cover of a track or an album, or the picture of an artist. It fills the
/// box it is given; what of the picture does not fit in there is cut off.
///
/// While the picture loads, a shimmer in the same shape stands in its place, on
/// the clock of the page. Without a picture, and after a load that failed, a
/// [CoverPlaceholder] does, whatever the [shape]. A load that failed is tried
/// again when the connection returns.
///
/// A screen reader skips it.
class Cover extends StatelessWidget {
  const Cover(
    this.coverArtId, {
    super.key,
    this.shape = CoverShape.square,
    this.seed = 0,
  });

  /// Null for something without a cover.
  final int? coverArtId;

  final CoverShape shape;

  /// The number of the row or tile, so that neighbours that load or have no
  /// picture are not typed alike.
  final int seed;

  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}

/// The place of a picture there is none of: a typed frame along the edges of
/// the box it is given, crossed from corner to corner. From a width of 100
/// pixels on it has the words 'No cover' in its middle.
///
/// A screen reader skips it.
class CoverPlaceholder extends StatelessWidget {
  const CoverPlaceholder({super.key, this.seed = 0});

  /// Picks the marks of the frame and the cross.
  final int seed;

  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}
