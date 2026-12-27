import 'package:frontend/models/library_item.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/ui/album_ui.dart';
import 'package:frontend/models/ui/artist_ui.dart';
import 'package:frontend/models/ui/track_ui.dart';

/// One row of a recently added list.
sealed class RecentlyAddedItem {
  const RecentlyAddedItem({required this.addedAt});

  /// `TrackUI.createdAt` of the track; for an artist or album, of its newest
  /// track.
  final int addedAt;

  /// The artist, album or track itself.
  LibraryItem get item;
}

final class RecentlyAddedArtist extends RecentlyAddedItem {
  const RecentlyAddedArtist(this.artist, {required super.addedAt});

  final ArtistUI artist;

  @override
  ArtistItem get item => ArtistItem(artist);
}

final class RecentlyAddedAlbum extends RecentlyAddedItem {
  const RecentlyAddedAlbum(this.album, {required super.addedAt});

  final AlbumUI album;

  @override
  AlbumItem get item => AlbumItem(album);
}

/// A row of [MediaKind.singles] or [MediaKind.tracks].
final class RecentlyAddedTrack extends RecentlyAddedItem {
  RecentlyAddedTrack(this.track) : super(addedAt: track.createdAt);

  final TrackUI track;

  @override
  TrackItem get item => TrackItem(track);
}
