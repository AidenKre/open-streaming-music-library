import 'package:drift/drift.dart';
import 'package:frontend/models/app/value_equal.dart';

/// What an artist has in the library, or, with the Downloaded filter, on this
/// device: the same rows as the lists of that artist.
final class ArtistFacts extends ValueEqual {
  ArtistFacts({
    required this.albumCount,
    required this.singleCount,
    required this.trackCount,
    required this.duration,
    required List<int> coverArtIds,
  }) : coverArtIds = List.unmodifiable(coverArtIds);

  /// The albums [coverArtIds] is about: the artist's first ones, from the
  /// oldest year, with unknown years last.
  static const coveredAlbums = 6;

  final int albumCount;

  /// The artist's tracks in single groupings. [trackCount] has them too.
  final int singleCount;
  final int trackCount;

  /// The length of all tracks together, in seconds. Null when that of a track
  /// is not known.
  final double? duration;

  /// The covers of the first [coveredAlbums] albums, in their order. An album
  /// without a cover is left out, and no later one takes its place.
  final List<int> coverArtIds;

  factory ArtistFacts.fromQueryRow(QueryRow row) => ArtistFacts(
    albumCount: row.read<int>('album_count'),
    singleCount: row.read<int>('single_count'),
    trackCount: row.read<int>('track_count'),
    duration: row.readNullable<double>('duration'),
    coverArtIds: [
      for (var place = 1; place <= coveredAlbums; place++)
        ?row.readNullable<int>('cover_$place'),
    ],
  );

  @override
  List<Object?> get fields => [
    albumCount,
    singleCount,
    trackCount,
    duration,
    coverArtIds,
  ];
}
