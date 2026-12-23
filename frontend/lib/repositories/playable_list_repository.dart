import 'package:frontend/database/database.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/collection_ref.dart';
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

/// Whether a list has a track, and whether it has one with a usable file on
/// this device.
typedef TracksInList = ({bool any, bool downloaded});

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
      () => _recentTracks(snapshots, downloadedOnly: downloadedOnly),
      expired: () => null,
    ),
    RankingList(:final snapshot) => _snapshots.readUnder(
      [snapshot],
      () async =>
          _tracksOf(await _rankedRows(list), downloadedOnly: downloadedOnly),
      expired: () => null,
    ),
  };

  /// What [list] has to play, live. A snapshot that has expired still counts.
  Stream<TracksInList> watchTracksIn(PlayableList list) => switch (list) {
    QueryList(:final query) => _browse.watchTracksInList(query),
    RecentlyPlayedList(:final snapshots) => _watchTracks(
      (downloadedOnly) =>
          _recentTracks(snapshots, downloadedOnly: downloadedOnly),
    ),
    RankingList() => _watchTracks(
      (downloadedOnly) async =>
          _tracksOf(await _rankedRows(list), downloadedOnly: downloadedOnly),
    ),
  }.distinct();

  Stream<TracksInList> _watchTracks(
    Future<List<String>> Function(bool downloadedOnly) read,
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
      if ((await read(true)).isNotEmpty) return (any: true, downloaded: true);
      return (any: (await read(false)).isNotEmpty, downloaded: false);
    },
  );

  Future<List<String>> _queryTracks(ListQuery query) async {
    final downloadedOnly = query.filter == LibraryFilter.downloaded;
    switch (query.kind) {
      case MediaKind.singles || MediaKind.tracks:
        return _browse.getListTrackUuids(query);
      case MediaKind.artists:
        final ids = await _browse.getListArtistIds(query);
        return _tracksOf([
          for (final id in ids) _ArtistRow(id),
        ], downloadedOnly: downloadedOnly);
      case MediaKind.albums:
        final ids = await _browse.getListAlbumIds(query);
        return _tracksOf([
          for (final id in ids) _AlbumRow(id),
        ], downloadedOnly: downloadedOnly);
    }
  }

  /// A snapshot taken with the Downloaded filter gives downloaded tracks only.
  Future<List<String>> _recentTracks(
    List<HistorySnapshotToken> snapshots, {
    required bool downloadedOnly,
  }) async {
    final instanceId = (await _binding.current())?.instanceId ?? '';
    final uuids = <String>{};
    for (final snapshot in snapshots) {
      final refs = await _recents.allRefs(snapshot);
      uuids.addAll(
        await _tracksOf([
          for (final ref in refs) ?_rowOf(ref, instanceId),
        ], downloadedOnly: downloadedOnly || _recents.downloadedOnly(snapshot)),
      );
    }
    return uuids.toList();
  }

  static _Row? _rowOf(RecentRef ref, String instanceId) {
    if (ref.type == RecentEntityType.track) return _TrackRow(ref.ref);
    final id = CollectionRef.tryParse(ref.ref, boundInstanceId: instanceId)?.id;
    if (id == null) return null;
    return ref.type == RecentEntityType.artist ? _ArtistRow(id) : _AlbumRow(id);
  }

  Future<List<_Row>> _rankedRows(RankingList list) async {
    final RankingList(:kind, :snapshot) = list;
    return switch (kind) {
      RankingKind.tracks => [
        for (final uuid in await _topTracks.allKeys(snapshot)) _TrackRow(uuid),
      ],
      RankingKind.artists => [
        for (final id in await _topArtists.allKeys(snapshot)) _ArtistRow(id),
      ],
      RankingKind.albums => [
        for (final id in await _topAlbums.allKeys(snapshot)) _AlbumRow(id),
      ],
    };
  }

  /// The tracks of [rows] in turn, each once, at its first place.
  Future<List<String>> _tracksOf(
    List<_Row> rows, {
    required bool downloadedOnly,
  }) async {
    final byArtist = await _browse.getTrackUuidsByArtist([
      for (final row in rows)
        if (row is _ArtistRow) row.id,
    ], downloadedOnly: downloadedOnly);
    final byAlbum = await _browse.getTrackUuidsByAlbum([
      for (final row in rows)
        if (row is _AlbumRow) row.id,
    ], downloadedOnly: downloadedOnly);
    final tracks = [
      for (final row in rows)
        if (row is _TrackRow) row.uuid,
    ];
    final kept = downloadedOnly
        ? {
            for (final track in await _browse.getTracksByUuids(tracks))
              if (track.isDownloaded) track.uuidId,
          }
        : tracks.toSet();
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
