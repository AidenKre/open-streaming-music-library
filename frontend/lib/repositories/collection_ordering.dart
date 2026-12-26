import 'package:frontend/database/database.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/list_query.dart';

/// The order of a track list: album by album in [albums] order (empty: not by
/// album), each in [tracks] order.
typedef TrackListOrder = ({
  List<AlbumOrderParameter> albums,
  List<OrderParameter> tracks,
});

/// The one model-owned order for every library list: a detail page's
/// rows, the queue a row tap builds, and the tracks a menu's Play next / Add
/// to queue (`BrowseRepository.getTracksForScope`) acts on all come from here,
/// so what a page shows is what plays. Views never pass order parameters.
/// Titles and names are ordered as `orderText` compares them, an artist's or
/// album's without a leading "The ".
abstract final class CollectionOrdering {
  /// An album's tracks: disc, then track number (missing counts as 0), then
  /// title, then uuid. No per-track-artist key, so a compilation plays in track
  /// order.
  static final List<OrderParameter> albumTracks = [
    OrderParameter(column: 'disc_number', nullsAs: 0),
    OrderParameter(column: 'track_number', nullsAs: 0),
    OrderParameter(column: 'title', byOrderText: true),
    OrderParameter(column: 'uuid_id'),
  ];

  /// The whole library (Tracks and Downloaded lists): the artist the track
  /// names, album (both unknown last), disc, track (both missing first), title,
  /// uuid.
  /// A track that names another artist than its album, such as a guest, stands
  /// with that artist, away from the album. The ids keep apart what is ordered
  /// as one name: the artists "The Band" and "Band", and the albums "The Wall"
  /// and "Wall" of one artist; tracks without an album stay one group. The
  /// index `idx_tm_library_queue_order` holds this order.
  static final List<OrderParameter> libraryTracks = [
    OrderParameter(column: 'artist', byOrderText: true, nullsLast: true),
    OrderParameter(column: 'artist_id'),
    OrderParameter(column: 'album', byOrderText: true, nullsLast: true),
    OrderParameter(column: 'album_id', whereKnown: 'album'),
    OrderParameter(column: 'disc_number'),
    OrderParameter(column: 'track_number'),
    OrderParameter(column: 'title', byOrderText: true),
    OrderParameter(column: 'uuid_id'),
  ];

  /// Tracks by title (unknown last), then uuid. The index
  /// `idx_tm_title_order` holds this order.
  static final List<OrderParameter> tracksByTitle = [
    OrderParameter(column: 'title', byOrderText: true, nullsLast: true),
    OrderParameter(column: 'uuid_id'),
  ];

  /// Tracks by the artist they name (unknown last), then [tracksByTitle]. The
  /// name with its "The" keeps the tracks of "The Band" and "Band" apart. The
  /// artist id is that of the album's artist, so it would split the tracks of
  /// one name.
  static final List<OrderParameter> tracksByArtist = [
    OrderParameter(column: 'artist', byOrderText: true, nullsLast: true),
    OrderParameter(column: 'artist', countsThe: true),
    ...tracksByTitle,
  ];

  /// Tracks by year, oldest first (unknown last), then [tracksByTitle].
  static final List<OrderParameter> tracksByYear = [
    OrderParameter(column: 'year', nullsLast: true),
    ...tracksByTitle,
  ];

  /// Tracks by the time they were added, newest first; those of one time album
  /// by album, each in [albumTracks] order. The index `idx_tracks_added_order`
  /// gives the times in order.
  static final List<OrderParameter> tracksByAdded = [
    OrderParameter(column: 'created_at', isAscending: false),
    OrderParameter(column: 'album_id'),
    ...albumTracks,
  ];

  /// Tracks by their newest listen (never played last), then
  /// [tracksByTitle].
  static final List<OrderParameter> tracksByPlayed = [
    OrderParameter(
      column: 'last_played_at',
      isAscending: false,
      nullsLast: true,
    ),
    ...tracksByTitle,
  ];

  /// Tracks a search finds, the best match first, as in
  /// `BrowseRepository.search`.
  static final List<OrderParameter> tracksByMatch = [
    OrderParameter(column: 'match_rank'),
    OrderParameter(column: 'match_id'),
  ];

  /// An artist's albums: the named ones, then the single groupings; each from
  /// the oldest year (unknown last), then name, album id.
  static final List<AlbumOrderParameter> artistAlbums = [
    AlbumOrderParameter(column: 'is_single_grouping'),
    AlbumOrderParameter(column: 'year', nullsLast: true),
    AlbumOrderParameter(column: 'name', nullsLast: true),
    AlbumOrderParameter(column: 'id'),
  ];

  /// An artist's tracks, album by album as the artist's page shows them.
  static final TrackListOrder artistTracks = (
    albums: artistAlbums,
    tracks: albumTracks,
  );

  /// Albums by title (unknown last), then album id.
  static final List<AlbumOrderParameter> albumsByTitle = [
    AlbumOrderParameter(column: 'name', nullsLast: true),
    AlbumOrderParameter(column: 'id'),
  ];

  /// Albums by artist name, then [albumsByTitle]. The artist id keeps the
  /// albums of "The Band" and "Band" apart, as in [allAlbums].
  static final List<AlbumOrderParameter> albumsByArtist = [
    AlbumOrderParameter(column: 'artist'),
    AlbumOrderParameter(column: 'artist_id'),
    ...albumsByTitle,
  ];

  /// Albums by year, oldest first (unknown last), then [albumsByTitle].
  static final List<AlbumOrderParameter> albumsByYear = [
    AlbumOrderParameter(column: 'year', nullsLast: true),
    ...albumsByTitle,
  ];

  /// Albums by the time their newest track was added, newest first, then
  /// album id.
  static final List<AlbumOrderParameter> albumsByAdded = [
    AlbumOrderParameter(column: 'added_at', isAscending: false),
    AlbumOrderParameter(column: 'id'),
  ];

  /// Albums by the newest listen of their tracks (never played last), then
  /// [albumsByTitle].
  static final List<AlbumOrderParameter> albumsByPlayed = [
    AlbumOrderParameter(
      column: 'last_played_at',
      isAscending: false,
      nullsLast: true,
    ),
    ...albumsByTitle,
  ];

  /// Albums in the order of [tracksByMatch].
  static final List<AlbumOrderParameter> albumsByMatch = [
    AlbumOrderParameter(column: 'match_rank'),
    AlbumOrderParameter(column: 'match_id'),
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

  /// Artists in the order of [albumsByAdded].
  static final List<ArtistOrderParameter> artistsByAdded = [
    ArtistOrderParameter(column: 'added_at', isAscending: false),
    ArtistOrderParameter(column: 'id'),
  ];

  /// Artists by the newest listen of their tracks (never played last), then
  /// [artistsByName].
  static final List<ArtistOrderParameter> artistsByPlayed = [
    ArtistOrderParameter(
      column: 'last_played_at',
      isAscending: false,
      nullsLast: true,
    ),
    ...artistsByName,
  ];

  /// Artists in the order of [tracksByMatch].
  static final List<ArtistOrderParameter> artistsByMatch = [
    ArtistOrderParameter(column: 'match_rank'),
    ArtistOrderParameter(column: 'match_id'),
  ];

  static List<ArtistOrderParameter> artistsSortedBy(LibrarySort sort) =>
      switch (sort) {
        LibrarySort.title ||
        LibrarySort.artist ||
        LibrarySort.year => artistsByName,
        LibrarySort.dateAdded => artistsByAdded,
        LibrarySort.recentlyPlayed => artistsByPlayed,
        LibrarySort.bestMatch => artistsByMatch,
        LibrarySort.album => throw ArgumentError.value(sort, 'sort'),
      };

  static List<AlbumOrderParameter> albumsSortedBy(LibrarySort sort) =>
      switch (sort) {
        LibrarySort.title => albumsByTitle,
        LibrarySort.artist => albumsByArtist,
        LibrarySort.year => albumsByYear,
        LibrarySort.dateAdded => albumsByAdded,
        LibrarySort.recentlyPlayed => albumsByPlayed,
        LibrarySort.bestMatch => albumsByMatch,
        LibrarySort.album => throw ArgumentError.value(sort, 'sort'),
      };

  /// The order of the tracks or singles of [query].
  static TrackListOrder tracksListedBy(ListQuery query) => switch (query) {
    ListQuery(albumId: _?) => (albums: const [], tracks: albumTracks),
    ListQuery(sort: LibrarySort.album, artistId: _?) => artistTracks,
    _ => (albums: const [], tracks: _tracksSortedBy(query.sort)),
  };

  static List<OrderParameter> _tracksSortedBy(LibrarySort sort) =>
      switch (sort) {
        LibrarySort.title => tracksByTitle,
        LibrarySort.artist => tracksByArtist,
        LibrarySort.year => tracksByYear,
        LibrarySort.dateAdded => tracksByAdded,
        LibrarySort.recentlyPlayed => tracksByPlayed,
        LibrarySort.album => libraryTracks,
        LibrarySort.bestMatch => tracksByMatch,
      };

  /// Album order for an album grid: one artist's, or (null) every album.
  static List<AlbumOrderParameter> albumsFor(int? artistId) =>
      artistId == null ? allAlbums : artistAlbums;

  /// Track order for a track list: one album's, or (null) the library's.
  static List<OrderParameter> tracksFor(AlbumScope? album) =>
      album == null ? libraryTracks : albumTracks;
}
