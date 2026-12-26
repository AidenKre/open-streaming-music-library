import 'package:collection/collection.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/database/statement_ids.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/models/duration_text.dart';
import 'package:frontend/models/facts_text.dart';
import 'package:frontend/models/known_total.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/sample_rate_text.dart';
import 'package:frontend/models/ui/album_ui.dart';
import 'package:frontend/models/ui/collection_facts.dart';
import 'package:frontend/models/ui/collection_info.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/codec_support.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/browse_repository.dart';
import 'package:frontend/repositories/table_watch.dart';
import 'package:frontend/services/quality_presets.dart';
import 'package:riverpod/riverpod.dart';

/// Reads an album or an artist for its Get info page.
class CollectionInfoRepository {
  const CollectionInfoRepository(this._db, this._browse);

  final AppDatabase _db;
  final BrowseRepository _browse;

  /// The live album or artist [opened]. Once the library has it no more, the
  /// one that lists most of the tracks it had: an edit can give them another
  /// album or artist. Null while the library has neither.
  Stream<CollectionInfo?> watch(CollectionScope opened) {
    var listed = const <String>[];
    return watchTables(
      _db,
      [_db.artists, _db.albums, _db.trackmetadata, _db.tracks],
      () async {
        final read = await _read(opened) ?? await _readHolderOf(listed, opened);
        if (read == null) return null;
        listed = [for (final track in read.listed) track.uuidId];
        return read.info;
      },
      quietTime: burstQuietTime,
    );
  }

  /// With the tracks that are listed under it; null when there are none.
  Future<({CollectionInfo info, List<TrackUI> listed})?> _read(
    CollectionScope scope,
  ) async {
    final tracks = await _browse.getTracksForScope(scope, offline: false);
    if (tracks.isEmpty) return null;
    final info = switch (scope) {
      AlbumScope(:final albumId) => await _albumInfo(albumId, tracks),
      ArtistScope() => await _artistInfo(scope, tracks),
    };
    return info == null ? null : (info: info, listed: tracks);
  }

  /// [_read] for the album, or artist, that most of the tracks [uuids] are
  /// under, as [gone] is one.
  Future<({CollectionInfo info, List<TrackUI> listed})?> _readHolderOf(
    List<String> uuids,
    CollectionScope gone,
  ) async {
    final tracks = await _browse.getTracksByUuids(uuids);
    final holders = groupBy(
      tracks.map(TrackScope.new),
      (track) => switch (gone) {
        AlbumScope() => track.album,
        ArtistScope() => track.artist,
      },
    )..remove(null);
    final holder = maxBy(holders.entries, (entry) => entry.value.length)?.key;
    return holder == null ? null : _read(holder);
  }

  Future<AlbumInfo?> _albumInfo(int albumId, List<TrackUI> tracks) async {
    final album = (await _browse.getAlbumsByIds([albumId])).firstOrNull;
    if (album == null) return null;
    return AlbumInfo(
      album: album,
      editedTracks: tracks,
      facts: AlbumInfoFacts(
        trackCount: tracks.length,
        length: _lengthOf(tracks),
        serverBytes: totalMasterSizeBytes(tracks),
        downloadedCount: _downloadedOf(tracks),
        addedAt: tracks.map((track) => track.createdAt).max,
        format: _formatOf(tracks),
        discCount: _discsOf(tracks),
        downloadedQuality: qualityLabelOrNull(
          _sharedBy(
            tracks.where((track) => track.isDownloaded),
            (track) => track.downloadedQuality,
          ),
        ),
      ),
    );
  }

  Future<ArtistInfo?> _artistInfo(
    ArtistScope scope,
    List<TrackUI> tracks,
  ) async {
    final artist = (await _browse.getArtistsByIds([
      scope.artistId,
    ])).firstOrNull;
    if (artist == null) return null;
    final named = await _tracksNaming(scope, tracks);
    final albums = await _albumsOf([...tracks, ...named]);
    final onAlbum = _byAlbum(tracks, albums);
    return ArtistInfo(
      scope: scope,
      name: artist.name,
      editedTracks: named,
      facts: ArtistInfoFacts(
        trackCount: tracks.length,
        length: _lengthOf(tracks),
        serverBytes: totalMasterSizeBytes(tracks),
        downloadedCount: _downloadedOf(tracks),
        addedAt: tracks.map((track) => track.createdAt).min,
        albumCount: onAlbum.length,
        singleCount: _singlesAmong(tracks, albums),
      ),
      namePlaces: NamePlaces(
        albums: [
          for (final MapEntry(key: album, value: tracks) in _byAlbum(
            named,
            albums,
          ).entries)
            NamedAlbum(
              albumId: album.id,
              title: albumDetailTitle(album),
              year: album.year,
              coverArtId: album.coverArtId,
              trackCount: tracks.length,
            ),
        ],
        singleCount: _singlesAmong(named, albums),
      ),
    );
  }

  /// The tracks with the name of [artist]: first those of [listed], in their
  /// order, then those under other artists.
  Future<List<TrackUI>> _tracksNaming(
    ArtistScope artist,
    List<TrackUI> listed,
  ) async {
    final uuids = {
      for (final track in await _db.tracksNamingArtist(artist.artistId))
        track.uuidId,
    };
    final own = listed.where((track) => uuids.contains(track.uuidId)).toList();
    uuids.removeAll(own.map((track) => track.uuidId));
    return [...own, ...await _browse.getTracksByUuids(uuids.toList())];
  }

  Future<Map<int, AlbumUI>> _albumsOf(List<TrackUI> tracks) async {
    final ids = {for (final track in tracks) ?track.albumId};
    return {
      for (final slice in ids.slices(idsPerStatement))
        for (final album in await _browse.getAlbumsByIds(slice))
          album.id: album,
    };
  }

  /// Those of [tracks] on an album, which a single is not, in their order.
  static Map<AlbumUI, List<TrackUI>> _byAlbum(
    List<TrackUI> tracks,
    Map<int, AlbumUI> albums,
  ) {
    final byAlbum = <AlbumUI, List<TrackUI>>{};
    for (final track in tracks) {
      final album = albums[track.albumId];
      if (album == null || album.isSingleGrouping) continue;
      byAlbum.putIfAbsent(album, () => []).add(track);
    }
    return byAlbum;
  }

  static int _singlesAmong(List<TrackUI> tracks, Map<int, AlbumUI> albums) =>
      tracks
          .where((track) => albums[track.albumId]?.isSingleGrouping ?? false)
          .length;

  static int _downloadedOf(List<TrackUI> tracks) =>
      tracks.where((track) => track.isDownloaded).length;

  static Duration? _lengthOf(List<TrackUI> tracks) {
    final milliseconds = knownTotal(
      tracks.map((track) => durationOfSeconds(track.duration)?.inMilliseconds),
    );
    return milliseconds == null ? null : Duration(milliseconds: milliseconds);
  }

  static String _oneFormat(String codec, List<TrackUI> tracks) {
    final bits = _sharedBy(tracks, (track) => track.bitDepth);
    final hz = _sharedBy(tracks, (track) => track.sampleRateHz);
    final format = joinKnownFacts([
      codec,
      if (bits != null) formatBitDepth(bits),
      if (hz != null) formatSampleRate(hz),
    ])!;
    return tracks.length == 1
        ? format
        : '$format (all ${formatCount(tracks.length)})';
  }

  /// The value that every one of [tracks] has; null where one differs or has
  /// none.
  static T? _sharedBy<T>(
    Iterable<TrackUI> tracks,
    T? Function(TrackUI track) valueOf,
  ) {
    final values = tracks.map(valueOf).toSet();
    return values.length == 1 ? values.single : null;
  }

  static int? _discsOf(List<TrackUI> tracks) {
    final discs = {for (final track in tracks) track.discNumber};
    return discs.contains(null) ? null : discs.length;
  }

  static String? _formatOf(List<TrackUI> tracks) {
    final counts = <String, int>{};
    for (final track in tracks) {
      final codec = AudioCodecFamily.labelOf(track.codec);
      if (codec != null) counts[codec] = (counts[codec] ?? 0) + 1;
    }
    if (counts.isEmpty) return null;
    if (counts.values.first == tracks.length) {
      return _oneFormat(counts.keys.first, tracks);
    }
    final commonFirst = counts.entries.sorted(
      (a, b) => b.value != a.value
          ? b.value.compareTo(a.value)
          : a.key.compareTo(b.key),
    );
    return [
      for (final MapEntry(key: codec, value: count) in commonFirst)
        '$codec ${formatCount(count)}',
    ].join(', ');
  }
}

final collectionInfoRepositoryProvider = Provider<CollectionInfoRepository>(
  (ref) => CollectionInfoRepository(
    ref.watch(databaseProvider),
    ref.watch(browseRepositoryProvider),
  ),
);

/// [CollectionInfoRepository.watch], while something listens.
final collectionInfoProvider = StreamProvider.autoDispose
    .family<CollectionInfo?, CollectionScope>(
      (ref, opened) =>
          ref.watch(collectionInfoRepositoryProvider).watch(opened),
    );
