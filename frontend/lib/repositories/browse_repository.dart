import 'package:drift/drift.dart' show QueryRow;
import 'package:frontend/database/database.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/ui/album_summary.dart';
import 'package:frontend/models/ui/album_ui.dart';
import 'package:frontend/models/ui/artist_ui.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/repositories/collection_ordering.dart';

/// Entity kinds a [BrowseRepository.search] can be asked for.
enum SearchType { artists, albums, tracks }

/// One row of a recently added list.
sealed class RecentlyAddedItem {
  const RecentlyAddedItem({required this.addedAt});

  /// `TrackUI.createdAt` of the track; for an artist or album, of its newest
  /// track.
  final int addedAt;
}

final class RecentlyAddedArtist extends RecentlyAddedItem {
  const RecentlyAddedArtist(this.artist, {required super.addedAt});

  final ArtistUI artist;
}

final class RecentlyAddedAlbum extends RecentlyAddedItem {
  const RecentlyAddedAlbum(this.album, {required super.addedAt});

  final AlbumUI album;
}

/// A row of [MediaKind.singles] or [MediaKind.tracks].
final class RecentlyAddedTrack extends RecentlyAddedItem {
  RecentlyAddedTrack(this.track) : super(addedAt: track.createdAt);

  final TrackUI track;
}

/// What a search answers: at most the requested number of rows per kind, and
/// per kind whether MORE matches exist than the rows returned (the
/// `more…` flags). The flags travel with the rows they describe.
typedef LibrarySearchResults = ({
  List<ArtistUI> artists,
  List<AlbumUI> albums,
  List<TrackUI> tracks,
  bool moreArtists,
  bool moreAlbums,
  bool moreTracks,
});

const LibrarySearchResults emptySearchResults = (
  artists: <ArtistUI>[],
  albums: <AlbumUI>[],
  tracks: <TrackUI>[],
  moreArtists: false,
  moreAlbums: false,
  moreTracks: false,
);

/// One [LibrarySort] for every kind. [newestFirst] puts the time an album
/// or artist was added ahead of its own order.
typedef _SortOrder = ({
  bool newestFirst,
  List<OrderParameter> tracks,
  List<AlbumOrderParameter> albums,
  List<ArtistOrderParameter> artists,
});

class BrowseRepository {
  final AppDatabase _db;

  BrowseRepository(this._db);

  /// Grid membership rule. [downloadedOnly] is an explicit Downloaded filter
  /// (a chip, which owns its own offline provenance). [offline] is the
  /// observed connectivity of a grid WITHOUT a chip (an artist's albums):
  /// offline such a grid shows only entries with something downloaded. Views
  /// pass observed state; this decides membership.
  ///
  /// A page WITH a chip must pass `offline: false`: the chip already applies
  /// offline auto-selection and must stay user-overridable;
  /// passing connectivity too would lock it on while offline.
  static bool _gridDownloadedOnly(bool downloadedOnly, bool offline) =>
      downloadedOnly || offline;

  // ── Albums ──────────────────────────────────────────────────────────────

  Stream<List<AlbumUI>> watchAlbums({
    int? artistId,
    int? limit,
    bool downloadedOnly = false,
    bool offline = false,
  }) {
    return _db
        .watchAlbums(
          artistId: artistId,
          orderBy: CollectionOrdering.albumsFor(artistId),
          limit: limit,
          downloadedOnly: _gridDownloadedOnly(downloadedOnly, offline),
        )
        .map((rows) => rows.map(AlbumUI.fromQueryRow).toList(growable: false));
  }

  /// The live summary of [album], over the tracks [watchTracks] lists for it.
  /// Null while the library has no such album or no track of it.
  Stream<AlbumSummary?> watchAlbumSummary(AlbumScope album) {
    return _db
        .watchAlbumSummary(artistId: album.artistId, albumId: album.albumId)
        .map(
          (rows) => rows.isEmpty ? null : AlbumSummary.fromQueryRow(rows.first),
        );
  }

  // ── Artists ─────────────────────────────────────────────────────────────

  Stream<List<ArtistUI>> watchArtists({
    int? limit,
    bool downloadedOnly = false,
    bool offline = false,
  }) {
    return _db
        .watchArtists(
          orderBy: CollectionOrdering.artistsByName,
          limit: limit,
          downloadedOnly: _gridDownloadedOnly(downloadedOnly, offline),
        )
        .map((rows) => rows.map(ArtistUI.fromQueryRow).toList(growable: false));
  }

  // ── Singles ─────────────────────────────────────────────────────────────

  /// Live list of singles: one row per track of an album whose
  /// [AlbumUI.isSingleGrouping] is true.
  ///
  /// [artistId] keeps one artist's singles. [query] keeps the ones [search]
  /// finds for it; null or blank keeps all. The page is cut after both filters
  /// and the sort: [offset] rows are skipped, then at most [limit] returned
  /// (null: all the rest).
  Stream<List<TrackUI>> watchSingles({
    int? artistId,
    String? query,
    LibrarySort sort = LibrarySort.title,
    int? limit,
    int offset = 0,
  }) {
    return _db
        .watchSingles(
          orderBy: _sortOrder(sort).tracks,
          artistId: artistId,
          query: query,
          limit: limit,
          offset: offset,
        )
        .map((rows) => rows.map(TrackUI.fromQueryRow).toList(growable: false));
  }

  // ── Recently added ──────────────────────────────────────────────────────

  /// Live page of what the library holds of one [kind], in [sort] order, with
  /// no time window. An artist or album is one row whatever its track count,
  /// and one without a track is not listed. Albums leave single groupings out;
  /// singles are the rows of [watchSingles], and tracks are all of them.
  /// [offset] rows are skipped, then at most [limit] returned (null: all the
  /// rest).
  Stream<List<RecentlyAddedItem>> watchRecentlyAdded(
    MediaKind kind, {
    LibrarySort sort = LibrarySort.dateAdded,
    int? limit,
    int offset = 0,
  }) {
    final order = _sortOrder(sort);
    return switch (kind) {
      MediaKind.artists => _watchAddedArtists(order, limit, offset),
      MediaKind.albums => _watchAddedAlbums(order, limit, offset),
      MediaKind.singles =>
        _db
            .watchSingles(orderBy: order.tracks, limit: limit, offset: offset)
            .map(_addedTracks),
      MediaKind.tracks =>
        _db
            .watchTracks(orderBy: order.tracks, limit: limit, offset: offset)
            .map(_addedTracks),
    };
  }

  static _SortOrder _sortOrder(LibrarySort sort) => switch (sort) {
    LibrarySort.dateAdded => (
      newestFirst: true,
      tracks: CollectionOrdering.tracksByAdded,
      albums: [AlbumOrderParameter(column: 'id')],
      artists: [ArtistOrderParameter(column: 'id')],
    ),
    LibrarySort.title => (
      newestFirst: false,
      tracks: CollectionOrdering.tracksByTitle,
      albums: CollectionOrdering.albumsByTitle,
      artists: CollectionOrdering.artistsByName,
    ),
    LibrarySort.artist => (
      newestFirst: false,
      tracks: CollectionOrdering.tracksByArtist,
      albums: CollectionOrdering.albumsByArtist,
      artists: CollectionOrdering.artistsByName,
    ),
    LibrarySort.year => (
      newestFirst: false,
      tracks: CollectionOrdering.tracksByYear,
      albums: CollectionOrdering.albumsByYear,
      artists: CollectionOrdering.artistsByName,
    ),
  };

  static List<RecentlyAddedItem> _addedTracks(List<QueryRow> rows) => [
    for (final row in rows) RecentlyAddedTrack(TrackUI.fromQueryRow(row)),
  ];

  Stream<List<RecentlyAddedItem>> _watchAddedArtists(
    _SortOrder order,
    int? limit,
    int offset,
  ) {
    return _db
        .watchArtistsByAdded(
          orderBy: order.artists,
          newestFirst: order.newestFirst,
          limit: limit,
          offset: offset,
        )
        .map(
          (rows) => [
            for (final row in rows)
              RecentlyAddedArtist(
                ArtistUI.fromQueryRow(row),
                addedAt: row.read<int>('added_at'),
              ),
          ],
        );
  }

  Stream<List<RecentlyAddedItem>> _watchAddedAlbums(
    _SortOrder order,
    int? limit,
    int offset,
  ) {
    return _db
        .watchAlbumsByAdded(
          orderBy: order.albums,
          newestFirst: order.newestFirst,
          limit: limit,
          offset: offset,
        )
        .map(
          (rows) => [
            for (final row in rows)
              RecentlyAddedAlbum(
                AlbumUI.fromQueryRow(row),
                addedAt: row.read<int>('added_at'),
              ),
          ],
        );
  }

  // ── Tracks ──────────────────────────────────────────────────────────────

  Stream<List<TrackUI>> watchTracks({
    AlbumScope? album,
    int? limit,
    bool downloadedOnly = false,
  }) {
    return _db
        .watchTracks(
          orderBy: CollectionOrdering.tracksFor(album),
          artistId: album?.artistId,
          albumId: album?.albumId,
          limit: limit,
          downloadedOnly: downloadedOnly,
        )
        .map((rows) => rows.map(TrackUI.fromQueryRow).toList(growable: false));
  }

  /// Live list of downloaded tracks that changed on the server since they
  /// were downloaded and haven't been dismissed. The stale rule is applied in
  /// SQL ([staleDownloadPredicate]), not by mapping every downloaded row.
  Stream<List<TrackUI>> watchStaleDownloads() {
    return _db.watchStaleDownloads().map(
      (rows) => rows.map(TrackUI.fromQueryRow).toList(growable: false),
    );
  }

  /// Live list of downloads that failed to play although their file exists.
  Stream<List<TrackUI>> watchDamagedDownloads() {
    return _db.watchDamagedDownloads().map(
      (rows) => rows.map(TrackUI.fromQueryRow).toList(growable: false),
    );
  }

  // ── Track loading for queue operations ──────────────────────────────────

  /// The current state of a single track, or null if it no longer exists.
  /// Used to re-check a track's revision/codec right before an action that
  /// needs fresh state (e.g. after a `/changes` sync, before enqueuing a
  /// conversion) rather than trusting a possibly-stale in-memory `TrackUI`.
  Future<TrackUI?> getTrack(String uuidId) async {
    final rows = await _db.getTrackByUuid(uuidId);
    if (rows.isEmpty) return null;
    return TrackUI.fromQueryRow(rows.first);
  }

  /// Live form of [getTrack] (null while the track isn't in the local DB).
  Stream<TrackUI?> watchTrack(String uuidId) {
    return _db
        .watchTrackByUuid(uuidId)
        .map((rows) => rows.isEmpty ? null : TrackUI.fromQueryRow(rows.first));
  }

  /// The one membership query for library actions: which tracks a
  /// Play next / Add to queue / Download / Delete on [scope] acts on, in the
  /// same [CollectionOrdering] the scope's page shows.
  ///
  /// [offline] is the caller's observed connectivity. Online, an album or
  /// artist scope is its full collection; offline it narrows to the members
  /// with a usable local file (file path recorded, not damaged), in the same
  /// order. The query does not stat files. An explicit track list narrows the
  /// same way, in list order; a single track is never narrowed.
  Future<List<TrackUI>> getTracksForScope(
    LibraryScope scope, {
    required bool offline,
  }) async {
    switch (scope) {
      case AlbumScope(:final artistId, :final albumId):
        return _tracksForAlbum(artistId, albumId, downloadedOnly: offline);
      case ArtistScope(:final artistId):
        return _tracksForArtist(artistId, downloadedOnly: offline);
      case TrackScope(:final track):
        return [track];
      case TracksScope(:final tracks):
        return offline
            ? tracks.where((t) => t.isDownloaded).toList(growable: false)
            : tracks;
    }
  }

  /// An album's tracks in [CollectionOrdering.albumTracks].
  Future<List<TrackUI>> _tracksForAlbum(
    int artistId,
    int albumId, {
    required bool downloadedOnly,
  }) async {
    final rows = await _db.getTracks(
      orderBy: CollectionOrdering.albumTracks,
      artistId: artistId,
      albumId: albumId,
      downloadedOnly: downloadedOnly,
    );
    return rows.map(TrackUI.fromQueryRow).toList(growable: false);
  }

  /// An artist's tracks: the albums in the artist grid's order
  /// ([CollectionOrdering.artistAlbums]), each album's tracks in
  /// [CollectionOrdering.albumTracks]. Both orders are SQL; this only groups
  /// the ordered track rows by album, so neither is re-implemented in Dart.
  Future<List<TrackUI>> _tracksForArtist(
    int artistId, {
    required bool downloadedOnly,
  }) {
    return _db.transaction(() async {
      final albumRows = await _db.getAlbums(
        artistId: artistId,
        orderBy: CollectionOrdering.artistAlbums,
      );
      final trackRows = await _db.getTracks(
        orderBy: CollectionOrdering.albumTracks,
        artistId: artistId,
        downloadedOnly: downloadedOnly,
      );
      final byAlbum = <int?, List<TrackUI>>{};
      for (final row in trackRows) {
        final track = TrackUI.fromQueryRow(row);
        (byAlbum[track.albumId] ??= []).add(track);
      }
      return [
        for (final album in albumRows)
          ...?byAlbum.remove(album.read<int>('id')),
        // A track whose album is not among the artist's own albums (should
        // not happen with server-assigned ids) still plays, after them.
        for (final rest in byAlbum.values) ...rest,
      ];
    });
  }

  /// [tracks] read again whole from the DB (one query, bounded by the list's
  /// length), for lists that are snapshots rather than live queries (search
  /// results), so download state and tags are current. Order and length are
  /// kept; a row whose track has vanished is left as is.
  Future<List<TrackUI>> withFreshDownloadState(List<TrackUI> tracks) async {
    if (tracks.isEmpty) return tracks;
    final fresh = await getTracksByUuids(
      tracks.map((t) => t.uuidId).toList(growable: false),
    );
    final byUuid = {for (final t in fresh) t.uuidId: t};
    return tracks.map((t) => byUuid[t.uuidId] ?? t).toList(growable: false);
  }

  // ── By-ID resolvers ─────────────────────────────────────────────────────

  /// Albums for [ids] in one query, in the order requested; ids with
  /// no row are dropped. [downloadedArtOnly] only changes which cover is
  /// picked (usable downloads), never which albums come back.
  Future<List<AlbumUI>> getAlbumsByIds(
    List<int> ids, {
    bool downloadedArtOnly = false,
  }) async {
    final rows = await _db.getAlbumsByIds(
      ids,
      downloadedArtOnly: downloadedArtOnly,
    );
    return rows.map(AlbumUI.fromQueryRow).toList(growable: false);
  }

  /// Artists for [ids]; same contract as [getAlbumsByIds].
  Future<List<ArtistUI>> getArtistsByIds(
    List<int> ids, {
    bool downloadedArtOnly = false,
  }) async {
    final rows = await _db.getArtistsByIds(
      ids,
      downloadedArtOnly: downloadedArtOnly,
    );
    return rows.map(ArtistUI.fromQueryRow).toList(growable: false);
  }

  /// Tracks for [uuids], order preserved, missing dropped.
  Future<List<TrackUI>> getTracksByUuids(List<String> uuids) async {
    final rows = await _db.getTracksByUuids(uuids);
    return rows.map(TrackUI.fromQueryRow).toList(growable: false);
  }

  // ── Search ──────────────────────────────────────────────────────────────

  /// The one FTS search used by every search surface: the global Search page
  /// asks for all [types], an in-page browse search for just its own, and
  /// Home reuses the same call. [downloadedOnly] is applied inside
  /// the FTS query (before the per-type LIMIT), so a low-ranked downloaded
  /// match is never cut off. Keep [limitPerType] well under 999: hydration
  /// binds one SQL variable per hit.
  Future<LibrarySearchResults> search(
    String query, {
    Set<SearchType> types = const {
      SearchType.artists,
      SearchType.albums,
      SearchType.tracks,
    },
    int limitPerType = 5,
    bool downloadedOnly = false,
  }) async {
    // SQLite reads a negative LIMIT as "no limit".
    assert(
      limitPerType > 0 && limitPerType < 999,
      'limitPerType must be in 1..998, got $limitPerType',
    );
    if (types.isEmpty) return emptySearchResults;
    final results = await _db.getSearchResults(
      query,
      searchArtists: types.contains(SearchType.artists),
      searchAlbums: types.contains(SearchType.albums),
      searchTracks: types.contains(SearchType.tracks),
      limitPerType: limitPerType,
      downloadedOnly: downloadedOnly,
    );
    return (
      artists: results.artists
          .map(ArtistUI.fromQueryRow)
          .toList(growable: false),
      albums: results.albums.map(AlbumUI.fromQueryRow).toList(growable: false),
      tracks: results.tracks.map(TrackUI.fromQueryRow).toList(growable: false),
      moreArtists: results.moreArtists,
      moreAlbums: results.moreAlbums,
      moreTracks: results.moreTracks,
    );
  }
}
