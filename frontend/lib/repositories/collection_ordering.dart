import 'package:frontend/database/database.dart';
import 'package:frontend/models/library_scope.dart';

/// The one model-owned order for every library list: a detail page's
/// rows, the queue a row tap builds, and the tracks a menu's Play next / Add
/// to queue (`BrowseRepository.getTracksForScope`) acts on all come from here,
/// so what a page shows is what plays. Views never pass order parameters.
/// An artist's or album's name is ordered ignoring case and a leading "The ".
abstract final class CollectionOrdering {
  /// An album's tracks: disc, then track number (missing counts as 0), then
  /// case-insensitive title, then uuid. No per-track-artist key, so a
  /// compilation plays in track order.
  static final List<OrderParameter> albumTracks = [
    OrderParameter(column: 'disc_number', nullsAs: 0),
    OrderParameter(column: 'track_number', nullsAs: 0),
    OrderParameter(column: 'title', caseInsensitive: true),
    OrderParameter(column: 'uuid_id'),
  ];

  /// The whole library (Tracks and Downloaded lists): artist, album (unknown
  /// last), disc, track, uuid. The artist id keeps equal-named albums of "The
  /// Band" and "Band", which are ordered as one name, apart. The index
  /// `idx_tm_library_queue_order` holds this order.
  static final List<OrderParameter> libraryTracks = [
    OrderParameter(column: 'artist', caseInsensitive: true, nullsLast: true),
    OrderParameter(column: 'artist_id'),
    OrderParameter(column: 'album', caseInsensitive: true, nullsLast: true),
    OrderParameter(column: 'disc_number'),
    OrderParameter(column: 'track_number'),
    OrderParameter(column: 'uuid_id'),
  ];

  /// Tracks by title (case-insensitive, unknown last), then uuid.
  static final List<OrderParameter> tracksByTitle = [
    OrderParameter(column: 'title', caseInsensitive: true, nullsLast: true),
    OrderParameter(column: 'uuid_id'),
  ];

  /// Tracks by artist (unknown last), then [tracksByTitle].
  static final List<OrderParameter> tracksByArtist = [
    OrderParameter(column: 'artist', caseInsensitive: true, nullsLast: true),
    ...tracksByTitle,
  ];

  /// Tracks by year, oldest first (unknown last), then [tracksByTitle].
  static final List<OrderParameter> tracksByYear = [
    OrderParameter(column: 'year', nullsLast: true),
    ...tracksByTitle,
  ];

  /// Tracks by the time they were added, newest first, then uuid.
  static final List<OrderParameter> tracksByAdded = [
    OrderParameter(column: 'created_at', isAscending: false),
    OrderParameter(column: 'uuid_id'),
  ];

  /// An artist's album grid: year newest first (unknown last), Singles
  /// grouping last, name (case-insensitive), album id.
  static final List<AlbumOrderParameter> artistAlbums = [
    AlbumOrderParameter(column: 'year', isAscending: false, nullsLast: true),
    AlbumOrderParameter(column: 'is_single_grouping'),
    AlbumOrderParameter(column: 'name', nullsLast: true),
    AlbumOrderParameter(column: 'id'),
  ];

  /// Albums by title (case-insensitive, unknown last), then album id.
  static final List<AlbumOrderParameter> albumsByTitle = [
    AlbumOrderParameter(column: 'name', nullsLast: true),
    AlbumOrderParameter(column: 'id'),
  ];

  /// Albums by artist name, then [albumsByTitle].
  static final List<AlbumOrderParameter> albumsByArtist = [
    AlbumOrderParameter(column: 'artist'),
    ...albumsByTitle,
  ];

  /// Albums by year, oldest first (unknown last), then [albumsByTitle].
  static final List<AlbumOrderParameter> albumsByYear = [
    AlbumOrderParameter(column: 'year', nullsLast: true),
    ...albumsByTitle,
  ];

  /// Every album: by artist name, then each artist's grid order. The artist id
  /// keeps "The Band" and "Band", which are ordered as one name, apart.
  static final List<AlbumOrderParameter> allAlbums = [
    AlbumOrderParameter(column: 'artist'),
    AlbumOrderParameter(column: 'artist_id'),
    ...artistAlbums,
  ];

  /// Artists by name, then artist id.
  static final List<ArtistOrderParameter> artistsByName = [
    ArtistOrderParameter(column: 'name'),
    ArtistOrderParameter(column: 'id'),
  ];

  /// Album order for an album grid: one artist's, or (null) every album.
  static List<AlbumOrderParameter> albumsFor(int? artistId) =>
      artistId == null ? allAlbums : artistAlbums;

  /// Track order for a track list: one album's, or (null) the library's.
  static List<OrderParameter> tracksFor(AlbumScope? album) =>
      album == null ? libraryTracks : albumTracks;
}
