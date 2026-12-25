import 'package:collection/collection.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/collection_ref.dart';
import 'package:frontend/models/item_kind.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/playable_list.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/browse_repository.dart';
import 'package:frontend/repositories/history_snapshot.dart';
import 'package:frontend/repositories/listening_rank_pagers.dart';
import 'package:frontend/repositories/recently_played_repository.dart';
import 'package:frontend/repositories/recents_snapshot_pager.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/repositories/table_watch.dart';
import 'package:riverpod/riverpod.dart';

/// One row of a list, by its id.
sealed class _Row {
  const _Row();
}

final class _ArtistRow extends _Row {
  const _ArtistRow(this.id);
  final int id;
}

final class _AlbumRow extends _Row {
  const _AlbumRow(this.id);
  final int id;
}

final class _TrackRow extends _Row {
  const _TrackRow(this.uuid);
  final String uuid;
}

/// The rows one snapshot of the history holds. With [downloadedOnly] it was
/// taken with the Downloaded filter, and an artist or album in it stands for
/// its downloaded tracks alone.
typedef _SnapshotRows = ({List<_Row> rows, bool downloadedOnly});

/// The tracks a [PlayableList] stands for.
class PlayableListRepository {
  PlayableListRepository(
    this._db,
    this._browse,
    this._binding,
    this._snapshots,
    this._recents,
    this._topTracks,
    this._topArtists,
    this._topAlbums,
  );

  final AppDatabase _db;
  final BrowseRepository _browse;
  final ServerBindingRepository _binding;
  final HistorySnapshotService _snapshots;
  final RecentsSnapshotPager _recents;
  final TopTracksPager _topTracks;
  final TopArtistsPager _topArtists;
  final TopAlbumsPager _topAlbums;

  /// The uuids of the tracks of [list], each once, at its first place: every
  /// track, or with [downloadedOnly] those with a usable file. An artist or
  /// album gives its tracks in the order its own Play has. Null when a
  /// snapshot of [list] has expired.
  Future<List<String>?> trackUuids(
    PlayableList list, {
    required bool downloadedOnly,
  }) => switch (list) {
    QueryList(:final query) => _db.transaction(
      () => _queryTracks(downloadedOnly ? query.onlyDownloaded : query),
    ),
    RecentlyPlayedList(:final snapshots) => _snapshots.readUnder(
      snapshots,
      () async => _snapshotTracks(
        await _recentRows(snapshots),
        downloadedOnly: downloadedOnly,
      ),
      expired: () => null,
    ),
    RankingList(:final snapshot) => _snapshots.readUnder(
      [snapshot],
      () async => _snapshotTracks(
        await _rankedRows(list),
        downloadedOnly: downloadedOnly,
      ),
      expired: () => null,
    ),
  };

  /// What [list] has to play, live. A snapshot that has expired still counts.
  Stream<TracksInList> watchTracksIn(PlayableList list) => switch (list) {
    QueryList(:final query) => _browse.watchTracksInList(query),
    RecentlyPlayedList(:final snapshots) => _watchSnapshots(
      () => _recentRows(snapshots),
    ),
    RankingList() => _watchSnapshots(() => _rankedRows(list)),
  }.distinct();

  Stream<TracksInList> _watchSnapshots(
    Future<List<_SnapshotRows>> Function() read,
  ) => watchTables(
    _db,
    [
      _db.historyEvents,
      _db.tracks,
      _db.trackmetadata,
      _db.albums,
      _db.artists,
      _db.serverBinding,
    ],
    () async {
      final snapshots = await read();
      if (await _hasTrack(snapshots, downloadedOnly: true)) {
        return (any: true, downloaded: true);
      }
      return (
        any: await _hasTrack(snapshots, downloadedOnly: false),
        downloaded: false,
      );
    },
  );

  /// Whether [_snapshotTracks] would give a track. It stops at the first rows
  /// that have one.
  Future<bool> _hasTrack(
    List<_SnapshotRows> snapshots, {
    required bool downloadedOnly,
  }) async {
    for (final snapshot in snapshots) {
      for (final rows in snapshot.rows.slices(_rowsPerLook)) {
        final (:artistIds, :albumIds, :uuids) = _keysOf(rows);
        final hasTrack = await _browse.hasTrackAmong(
          artistIds: artistIds,
          albumIds: albumIds,
          uuids: uuids,
          filter: LibraryFilter.ofDownloadedOnly(
            downloadedOnly || snapshot.downloadedOnly,
          ),
        );
        if (hasTrack) return true;
      }
    }
    return false;
  }

  /// How many rows are searched at once for a track that can play.
  static const _rowsPerLook = 500;

  Future<List<String>> _queryTracks(ListQuery query) async {
    switch (query.kind) {
      case MediaKind.singles || MediaKind.tracks:
        return _browse.getListTrackUuids(query);
      case MediaKind.artists:
        final ids = await _browse.getListArtistIds(query);
        final tracks = await _browse.getTrackUuidsByArtist(
          ids,
          filters: query.filters,
        );
        return _inTurn(ids, tracks);
      case MediaKind.albums:
        final ids = await _browse.getListAlbumIds(query);
        final tracks = await _browse.getTrackUuidsByAlbum(
          ids,
          filters: query.filters,
        );
        return _inTurn(ids, tracks);
    }
  }

  /// The [tracks] of each of [ids], in the order of [ids].
  static List<String> _inTurn(List<int> ids, Map<int, List<String>> tracks) => [
    for (final id in ids) ...?tracks[id],
  ];

  /// The tracks of [snapshots] in turn, each once, at its first place.
  Future<List<String>> _snapshotTracks(
    List<_SnapshotRows> snapshots, {
    required bool downloadedOnly,
  }) async => {
    for (final snapshot in snapshots)
      ...await _tracksOf(
        snapshot.rows,
        downloadedOnly: downloadedOnly || snapshot.downloadedOnly,
      ),
  }.toList();

  Future<List<_SnapshotRows>> _recentRows(
    List<HistorySnapshotToken> snapshots,
  ) async {
    final instanceId = (await _binding.current())?.instanceId ?? '';
    return [
      for (final snapshot in snapshots)
        (
          rows: [
            for (final ref in await _recents.allRefs(snapshot))
              ?_rowOf(ref, instanceId),
          ],
          downloadedOnly: _recents.downloadedOnly(snapshot),
        ),
    ];
  }

  static _Row? _rowOf(RecentRef ref, String instanceId) {
    int? id() =>
        CollectionRef.tryParse(ref.ref, boundInstanceId: instanceId)?.id;
    return switch (ref.type) {
      ItemKind.track => _TrackRow(ref.ref),
      ItemKind.album => switch (id()) {
        final id? => _AlbumRow(id),
        null => null,
      },
      ItemKind.artist => switch (id()) {
        final id? => _ArtistRow(id),
        null => null,
      },
    };
  }

  Future<List<_SnapshotRows>> _rankedRows(RankingList list) async {
    final RankingList(:kind, :snapshot) = list;
    final rows = switch (kind) {
      ItemKind.track => [
        for (final uuid in await _topTracks.allKeys(snapshot)) _TrackRow(uuid),
      ],
      ItemKind.artist => [
        for (final id in await _topArtists.allKeys(snapshot)) _ArtistRow(id),
      ],
      ItemKind.album => [
        for (final id in await _topAlbums.allKeys(snapshot)) _AlbumRow(id),
      ],
    };
    return [(rows: rows, downloadedOnly: false)];
  }

  static ({List<int> artistIds, List<int> albumIds, List<String> uuids})
  _keysOf(List<_Row> rows) => (
    artistIds: [
      for (final row in rows)
        if (row is _ArtistRow) row.id,
    ],
    albumIds: [
      for (final row in rows)
        if (row is _AlbumRow) row.id,
    ],
    uuids: [
      for (final row in rows)
        if (row is _TrackRow) row.uuid,
    ],
  );

  /// The tracks of [rows] in turn, each once, at its first place.
  Future<List<String>> _tracksOf(
    List<_Row> rows, {
    required bool downloadedOnly,
  }) async {
    final (:artistIds, :albumIds, :uuids) = _keysOf(rows);
    final filters = {LibraryFilter.ofDownloadedOnly(downloadedOnly)};
    final byArtist = await _browse.getTrackUuidsByArtist(
      artistIds,
      filters: filters,
    );
    final byAlbum = await _browse.getTrackUuidsByAlbum(
      albumIds,
      filters: filters,
    );
    final kept = downloadedOnly
        ? await _browse.getDownloadedUuids(uuids)
        : uuids.toSet();
    return {
      for (final row in rows)
        ...switch (row) {
          _ArtistRow(:final id) => byArtist[id] ?? const [],
          _AlbumRow(:final id) => byAlbum[id] ?? const [],
          _TrackRow(:final uuid) => [if (kept.contains(uuid)) uuid],
        },
    }.toList();
  }
}

final playableListRepositoryProvider = Provider<PlayableListRepository>(
  (ref) => PlayableListRepository(
    ref.read(databaseProvider),
    ref.read(browseRepositoryProvider),
    ref.read(serverBindingRepositoryProvider),
    ref.read(historySnapshotServiceProvider),
    ref.read(recentsSnapshotPagerProvider),
    ref.read(topTracksPagerProvider),
    ref.read(topArtistsPagerProvider),
    ref.read(topAlbumsPagerProvider),
  ),
);
