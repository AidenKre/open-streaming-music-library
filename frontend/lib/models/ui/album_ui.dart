import 'package:drift/drift.dart';
import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/track_names.dart';

class AlbumUI extends ValueEqual {
  final int id;
  final String? name;
  final String? artist;
  final int artistId;
  final int? year;

  /// True for an album row that gathers an artist's tracks with no album.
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

  @override
  List<Object?> get fields => [
    id,
    name,
    artist,
    artistId,
    year,
    isSingleGrouping,
    coverArtId,
  ];
}

/// The name an album is shown with; a Singles grouping is named after
/// its artist.
String albumDetailTitle(AlbumUI album) => album.isSingleGrouping
    ? '${album.artist ?? unknownArtistName} - Singles'
    : (album.name ?? unknownAlbumName);
