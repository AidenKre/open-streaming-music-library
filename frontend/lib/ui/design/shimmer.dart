import 'package:flutter/widgets.dart';

/// How strongly a loading place is printed at [time], from 0.3 to 1: one wave
/// of 2 s that crosses all places on the page.
///
/// [seed] is the number of the row or tile; the wave reaches each one 0.44 s
/// after the one before. [along] is the position in it, from 0 to 1.
double shimmerWave(Duration time, {required int seed, double along = 0}) =>
    throw UnimplementedError();

/// The place of a cover that loads: a field of typed characters, in the muted
/// text colour, that fills the box it is given. A band of heavier ones crosses
/// it from the upper left to the lower right in 2 s.
///
/// Where [OsmlMotion] does not allow motion it stands as at time zero. A
/// screen reader skips it.
class CoverShimmer extends StatelessWidget {
  const CoverShimmer({super.key, this.seed = 0});

  /// The number of the tile. Neighbours are printed with other characters, and
  /// the band reaches each a little later than the one before.
  final int seed;

  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}

/// The two lines under a cover whose names load: dashes over 72% and 46% of
/// the width, 36 px high in all, that fade with [shimmerWave].
///
/// It stands still and is read as [CoverShimmer] is.
class NameShimmer extends StatelessWidget {
  const NameShimmer({super.key, this.seed = 0});

  /// The number of the tile.
  final int seed;

  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}

/// A list row that loads, as wide as its room and 46 px high: the outline of a
/// cover, two lines of dashes for the names and a short one for the length,
/// that fade with [shimmerWave].
///
/// It stands still and is read as [CoverShimmer] is.
class RowShimmer extends StatelessWidget {
  const RowShimmer({super.key, this.seed = 0});

  /// The number of the row. The names in each are of another length.
  final int seed;

  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}
