import 'package:drift/drift.dart';

class AlbumUI {
  final int id;
  final String? name;
  final String? artist;
  final int artistId;
  final int? year;

  /// The one definition of the grouping rule: true for an album that only
  /// gathers tracks with no album. Each of its tracks is a single, a release of
  /// one track (`BrowseRepository.watchSingles`).
  final bool isSingleGrouping;
  final int? coverArtId;

  const AlbumUI({
    required this.id,
    this.name,
    this.artist,
    required this.artistId,
    this.year,
    this.isSingleGrouping = false,
    this.coverArtId,
  });

  factory AlbumUI.fromQueryRow(QueryRow row) {
    return AlbumUI(
      id: row.read<int>('id'),
      name: row.readNullable<String>('name'),
      artist: row.readNullable<String>('artist'),
      artistId: row.read<int>('artist_id'),
      year: row.readNullable<int>('year'),
      isSingleGrouping: row.read<int>('is_single_grouping') == 1,
      coverArtId: row.readNullable<int>('cover_art_id'),
    );
  }
}
