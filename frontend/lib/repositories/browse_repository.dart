import 'package:collection/collection.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/database/statement_ids.dart';
import 'package:frontend/models/item_kind.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/recently_added_item.dart';
import 'package:frontend/models/ui/album_downloads.dart';
import 'package:frontend/models/ui/album_file_facts.dart';
import 'package:frontend/models/ui/album_summary.dart';
import 'package:frontend/models/ui/album_ui.dart';
import 'package:frontend/models/ui/artist_facts.dart';
import 'package:frontend/models/ui/artist_ui.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/repositories/collection_ordering.dart';
import 'package:frontend/repositories/table_watch.dart';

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

/// Some artists, albums and tracks, each by its id.
typedef PickedIds = ({
  List<int> artistIds,
  List<int> albumIds,
  Set<String> uuids,
});

/// What the library has of some [PickedIds].
typedef PickedTracks = ({
  /// The uuids of the tracks of each artist, in the artist's order. An artist
  /// that the library does not have is not in it.
  Map<int, List<String>> byArtist,

  /// The same for each album.
  Map<int, List<String>> byAlbum,

  /// Those of the picked tracks that the library has.
  Set<String> tracks,

  /// Those of all these tracks that have a usable file on this device.
  Set<String> downloaded,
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
  /// An album that got another artist is found by the one it had. Null while
  /// the library has no such album or no track of it. With
  /// [downloadedArtFirst] a cover that is on the device is taken before others.
  Stream<AlbumSummary?> watchAlbumSummary(
    AlbumScope album, {
    required bool downloadedArtFirst,
  }) {
    return _db
        .watchAlbumSummary(
          album.albumId,
          downloadedArtFirst: downloadedArtFirst,
        )
        .map(
          (rows) => rows.isEmpty ? null : AlbumSummary.fromQueryRow(rows.first),
        );
  }

  /// The live [AlbumFileFacts] of each of [albumIds], by album id, read in one
  /// statement however many there are, over the tracks [watchTracks] lists for
  /// the album. An album without such a track is absent.
  Stream<Map<int, AlbumFileFacts>> watchAlbumFileFacts(Iterable<int> albumIds) {
    return _db
        .watchAlbumFileFacts(albumIds)
        .map(
          (rows) => {
            for (final row in rows)
              row.read<int>('id'): AlbumFileFacts.fromQueryRow(row),
          },
        );
  }

  /// The live downloads of every album that has one, or only of [albumIds]: at
  /// most the first [limit] by the room they take on this device, the largest
  /// first and an unknown room last, then [CollectionOrdering.albumsByTitle].
  /// Counts the tracks [LibraryFilter.downloaded] keeps.
  Stream<DownloadsByAlbum> watchDownloadsByAlbum({
    Iterable<int>? albumIds,
    int? limit,
  }) {
    return _db
        .watchDownloadsByAlbum(
          albumIds: albumIds,
          equalSizes: CollectionOrdering.albumsByTitle,
          limit: limit,
        )
        .map(
          (rows) => (
            albums: rows
                .map(AlbumDownloads.fromQueryRow)
                .toList(growable: false),
            albumCount: rows.isEmpty ? 0 : rows.first.read<int>('album_count'),
          ),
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

  /// The artist [id], live. Null while the library does not have them; one
  /// without a track is there. [downloadedArtFirst] as in [watchAlbumSummary].
  Stream<ArtistUI?> watchArtist(int id, {required bool downloadedArtFirst}) =>
      _db
          .watchArtist(id, downloadedArtFirst: downloadedArtFirst)
          .map(
            (rows) => rows.isEmpty ? null : ArtistUI.fromQueryRow(rows.first),
          );

  /// The live facts of each of [artistIds], by artist id, read in one
  /// statement however many there are. The numbers are those of [watchCount]
  /// for the artist with the same filter. An id the library does not have is
  /// absent; an artist of whom the filter keeps nothing has zeros.
  Stream<Map<int, ArtistFacts>> watchArtistFacts(
    Iterable<int> artistIds, {
    bool downloadedOnly = false,
  }) {
    return _db
        .watchArtistFacts(
          artistIds,
          albumOrder: CollectionOrdering.artistAlbums,
          maxCovers: ArtistFacts.maxCovers,
          downloadedOnly: downloadedOnly,
        )
        .map(
          (rows) => {
            for (final row in rows)
              row.read<int>('id'): ArtistFacts.fromQueryRow(row),
          },
        );
  }

  // ── Library lists ───────────────────────────────────────────────────────

  // Each list is live and holds the rows of its [ListQuery] in its order:
  // [offset] rows are skipped, then at most [limit] returned (null: all the
  // rest). An artist or album without a track is not listed, and albums leave
  // single groupings out. A query of a kind the list does not hold is an
  // [ArgumentError].

  Stream<List<ArtistUI>> watchArtistRows(
    ListQuery query, {
    int? limit,
    int offset = 0,
  }) {
    _checkKind(query, const {MediaKind.artists});
    return _db
        .selectArtistList(
          query,
          orderBy: CollectionOrdering.artistsSortedBy(query.sort),
          limit: limit,
          offset: offset,
        )
        .watch()
        .map((rows) => rows.map(ArtistUI.fromQueryRow).toList(growable: false));
  }

  Stream<List<AlbumUI>> watchAlbumRows(
    ListQuery query, {
    int? limit,
    int offset = 0,
  }) {
    _checkKind(query, const {MediaKind.albums});
    return _db
        .selectAlbumList(
          query,
          orderBy: CollectionOrdering.albumsSortedBy(query.sort),
          limit: limit,
          offset: offset,
        )
        .watch()
        .map((rows) => rows.map(AlbumUI.fromQueryRow).toList(growable: false));
  }

  /// Tracks or singles; a single is a track of a single grouping.
  Stream<List<TrackUI>> watchTrackRows(
    ListQuery query, {
    int? limit,
    int offset = 0,
  }) {
    _checkKind(query, const {MediaKind.singles, MediaKind.tracks});
    final order = CollectionOrdering.tracksListedBy(query);
    return _db
        .watchTrackList(
          query,
          albumOrder: order.albums,
          orderBy: order.tracks,
          limit: limit,
          offset: offset,
        )
        .map((rows) => rows.map(TrackUI.fromQueryRow).toList(growable: false));
  }

  static void _checkKind(ListQuery query, Set<MediaKind> held) {
    if (!held.contains(query.kind)) {
      throw ArgumentError.value(query.kind, 'query.kind', 'not in this list');
    }
  }

  /// Live number of rows of the whole list of [query], of any kind.
  Stream<int> watchCount(ListQuery query) => _db.watchListCount(query);

  /// The rows of the list of [query], of any kind, each with the time it was
  /// added.
  Stream<List<RecentlyAddedItem>> watchRecentlyAdded(
    ListQuery query, {
    int? limit,
    int offset = 0,
  }) => switch (query.kind) {
    MediaKind.artists =>
      _db
          .selectArtistList(
            query,
            orderBy: CollectionOrdering.artistsSortedBy(query.sort),
            withAddedAt: true,
            limit: limit,
            offset: offset,
          )
          .watch()
          .map(
            (rows) => [
              for (final row in rows)
                RecentlyAddedArtist(
                  ArtistUI.fromQueryRow(row),
                  addedAt: row.read<int>('added_at'),
                ),
            ],
          ),
    MediaKind.albums =>
      _db
          .selectAlbumList(
            query,
            orderBy: CollectionOrdering.albumsSortedBy(query.sort),
            withAddedAt: true,
            limit: limit,
            offset: offset,
          )
          .watch()
          .map(
            (rows) => [
              for (final row in rows)
                RecentlyAddedAlbum(
                  AlbumUI.fromQueryRow(row),
                  addedAt: row.read<int>('added_at'),
                ),
            ],
          ),
    MediaKind.singles || MediaKind.tracks => watchTrackRows(
      query,
      limit: limit,
      offset: offset,
    ).map((rows) => [for (final track in rows) RecentlyAddedTrack(track)]),
  };

  /// What the list of [query] has to play, live.
  Stream<TracksInList> watchTracksInList(ListQuery query) =>
      _db.watchTracksInList(query);

  /// The uuids of the whole list of [query], of tracks or singles.
  Future<List<String>> getListTrackUuids(ListQuery query) {
    _checkKind(query, const {MediaKind.singles, MediaKind.tracks});
    final order = CollectionOrdering.tracksListedBy(query);
    return _db.getListTrackUuids(
      query,
      albumOrder: order.albums,
      orderBy: order.tracks,
    );
  }

  /// The ids of the whole list of [query], of artists.
  Future<List<int>> getListArtistIds(ListQuery query) async {
    _checkKind(query, const {MediaKind.artists});
    final rows = await _db
        .selectArtistList(
          query,
          orderBy: CollectionOrdering.artistsSortedBy(query.sort),
          idsOnly: true,
        )
        .get();
    return [for (final row in rows) row.read<int>('id')];
  }

  /// The ids of the whole list of [query], of albums.
  Future<List<int>> getListAlbumIds(ListQuery query) async {
    _checkKind(query, const {MediaKind.albums});
    final rows = await _db
        .selectAlbumList(
          query,
          orderBy: CollectionOrdering.albumsSortedBy(query.sort),
          idsOnly: true,
        )
        .get();
    return [for (final row in rows) row.read<int>('id')];
  }

  /// For each of [artistIds] the uuids of those tracks [getTracksForScope]
  /// gives for that artist that all [filters] keep, in its order; an artist
  /// without one is left out.
  Future<Map<int, List<String>>> getTrackUuidsByArtist(
    List<int> artistIds, {
    required Set<LibraryFilter> filters,
  }) {
    final order = CollectionOrdering.artistTracks;
    return _db.getTrackUuidsByArtist(
      artistIds,
      albumOrder: order.albums,
      orderBy: order.tracks,
      filters: filters,
    );
  }

  /// [getTrackUuidsByArtist] for albums, each with its own artist.
  Future<Map<int, List<String>>> getTrackUuidsByAlbum(
    List<int> albumIds, {
    required Set<LibraryFilter> filters,
  }) => _db.getTrackUuidsByAlbum(
    albumIds,
    orderBy: CollectionOrdering.albumTracks,
    filters: filters,
  );

  /// What the library has of [picked] now.
  Future<PickedTracks> getPickedTracks(PickedIds picked) => _readPicked(picked);

  /// Live form of [getPickedTracks]. A burst of writes is read in a few steps.
  Stream<PickedTracks> watchPickedTracks(PickedIds picked) => watchTables(
    _db,
    [_db.artists, _db.albums, _db.trackmetadata, _db.tracks],
    () => _readPicked(picked),
    quietTime: burstQuietTime,
  );

  Future<PickedTracks> _readPicked(PickedIds picked) async {
    final (:artistIds, :albumIds, :uuids) = picked;
    final byArtist = await getTrackUuidsByArtist(artistIds, filters: const {});
    final byAlbum = await getTrackUuidsByAlbum(albumIds, filters: const {});
    // The library also lists an album that has only tracks of other artists.
    final empty = albumIds.where((id) => !byAlbum.containsKey(id)).toList();
    for (final ids in empty.slices(idsPerStatement)) {
      for (final album in await getAlbumsByIds(ids)) {
        byAlbum[album.id] = const [];
      }
    }
    final tracks = {
      for (final track in await getTracksByUuids([...uuids])) track.uuidId,
    };
    final downloaded = await getDownloadedUuids([
      ...{...byArtist.values.flattened, ...byAlbum.values.flattened, ...tracks},
    ]);
    return (
      byArtist: byArtist,
      byAlbum: byAlbum,
      tracks: tracks,
      downloaded: downloaded,
    );
  }

  /// Whether [filter] keeps any of the tracks that [getTrackUuidsByArtist]
  /// gives for [artistIds] or [getTrackUuidsByAlbum] for [albumIds], or any of
  /// [uuids]. It reads none of them.
  Future<bool> hasTrackAmong({
    required List<int> artistIds,
    required List<int> albumIds,
    required List<String> uuids,
    required LibraryFilter filter,
  }) => _db.hasTrackAmong(
    artistIds: artistIds,
    albumIds: albumIds,
    uuids: uuids,
    filter: filter,
  );

  /// Those of [uuids] whose tracks have a usable file on this device.
  Future<Set<String>> getDownloadedUuids(List<String> uuids) =>
      _db.getDownloadedUuids(uuids);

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

  /// An artist's tracks in [CollectionOrdering.artistTracks].
  Future<List<TrackUI>> _tracksForArtist(
    int artistId, {
    required bool downloadedOnly,
  }) async {
    final order = CollectionOrdering.artistTracks;
    final rows = await _db.getTracks(
      albumOrder: order.albums,
      orderBy: order.tracks,
      artistId: artistId,
      downloadedOnly: downloadedOnly,
    );
    return rows.map(TrackUI.fromQueryRow).toList(growable: false);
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

  /// Live form of [getTracksByUuids].
  Stream<List<TrackUI>> watchTracksByUuids(List<String> uuids) => watchTables(
    _db,
    [_db.tracks, _db.trackmetadata],
    () => getTracksByUuids(uuids),
    quietTime: burstQuietTime,
  );

  // ── Search ──────────────────────────────────────────────────────────────

  /// The one search used by every search surface: the global Search page
  /// asks for all [types], an in-page browse search for just its own, and
  /// Home reuses the same call. [downloadedOnly] is applied inside the query
  /// of the matches (before the per-type LIMIT), so a low-ranked downloaded
  /// match is never cut off. [limitPerType] is at most [idsPerStatement]: one
  /// statement reads the rows of the hits.
  Future<LibrarySearchResults> search(
    String query, {
    Set<ItemKind> types = const {
      ItemKind.artist,
      ItemKind.album,
      ItemKind.track,
    },
    int limitPerType = 5,
    bool downloadedOnly = false,
  }) async {
    // SQLite reads a negative LIMIT as "no limit".
    assert(
      limitPerType > 0 && limitPerType <= idsPerStatement,
      'limitPerType must be in 1..$idsPerStatement, got $limitPerType',
    );
    if (types.isEmpty) return emptySearchResults;
    final results = await _db.getSearchResults(
      query,
      searchArtists: types.contains(ItemKind.artist),
      searchAlbums: types.contains(ItemKind.album),
      searchTracks: types.contains(ItemKind.track),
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
