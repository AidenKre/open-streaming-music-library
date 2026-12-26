import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/ui/album_ui.dart';
import 'package:frontend/models/ui/artist_ui.dart';
import 'package:frontend/models/ui/track_ui.dart';

/// One item of a library list, as the library holds it.
sealed class LibraryItem {
  const LibraryItem();

  /// No other item of its list has it.
  String get id;
  LibraryScope get scope;
}

final class ArtistItem extends LibraryItem {
  const ArtistItem(this.artist);

  final ArtistUI artist;

  @override
  String get id => '${artist.id}';

  @override
  ArtistScope get scope => ArtistScope(artistId: artist.id);
}

final class AlbumItem extends LibraryItem {
  const AlbumItem(this.album);

  final AlbumUI album;

  @override
  String get id => '${album.id}';

  @override
  AlbumScope get scope =>
      AlbumScope(artistId: album.artistId, albumId: album.id);
}

final class TrackItem extends LibraryItem {
  const TrackItem(this.track);

  final TrackUI track;

  @override
  String get id => track.uuidId;

  @override
  TrackScope get scope => TrackScope(track);
}

/// The tracks among [items], in their order.
List<TrackUI> tracksAmong(Iterable<LibraryItem> items) => [
  for (final item in items)
    if (item case TrackItem(:final track)) track,
];
