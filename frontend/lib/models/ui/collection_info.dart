import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/ui/album_ui.dart';
import 'package:frontend/models/ui/collection_facts.dart';
import 'package:frontend/models/ui/track_ui.dart';

/// An album or an artist as the library holds it now, for its Get info page.
sealed class CollectionInfo {
  CollectionInfo({required List<TrackUI> editedTracks})
    : editedTracks = List.unmodifiable(editedTracks);

  CollectionScope get scope;

  /// As a person reads it.
  String get title;

  /// The tracks that an edit of it changes, downloaded or not.
  final List<TrackUI> editedTracks;

  CollectionFacts get facts;
}

final class AlbumInfo extends CollectionInfo {
  AlbumInfo({
    required this.album,
    required super.editedTracks,
    required this.facts,
  });

  final AlbumUI album;

  @override
  AlbumScope get scope =>
      AlbumScope(artistId: album.artistId, albumId: album.id);

  @override
  String get title => albumDetailTitle(album);

  @override
  final AlbumInfoFacts facts;
}

/// Its [editedTracks] are those with the artist's name as Artist or Album
/// artist, also under another artist. Its [facts] are of the tracks listed
/// under the artist.
final class ArtistInfo extends CollectionInfo {
  ArtistInfo({
    required this.scope,
    required this.name,
    required super.editedTracks,
    required this.facts,
    required this.namePlaces,
  });

  @override
  final ArtistScope scope;

  final String name;

  @override
  String get title => name;

  @override
  final ArtistInfoFacts facts;

  final NamePlaces namePlaces;
}
