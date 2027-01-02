import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/conversion_job.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/playable_list.dart';
import 'package:frontend/models/playback_availability.dart';
import 'package:frontend/models/recently_added_item.dart';
import 'package:frontend/models/ui/album_summary.dart';
import 'package:frontend/models/ui/album_ui.dart';
import 'package:frontend/models/ui/artist_facts.dart';
import 'package:frontend/models/ui/artist_ui.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/playback/audio_state.dart';
import 'package:frontend/playback/playback_requests.dart';
import 'package:frontend/providers/conversion_available_provider.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/browse_repository.dart';
import 'package:frontend/scenarios/fakes/downloads_fakes.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';
import 'package:frontend/scenarios/fakes/sample_lists.dart';
import 'package:frontend/services/conversion/conversion_jobs_provider.dart';
import 'package:frontend/services/download_manager.dart' show DownloadResult;
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/library_actions.dart';
import 'package:frontend/services/library_sync_status.dart';

/// The sample library as the item menus and the pages of the library, an album
/// and an artist read and change it, in memory. Nothing of it sounds, and
/// nothing is on a disk or a server.
class ScenarioItems {
  ScenarioItems({
    this.isOffline = false,
    this.damagedUuid,
    this.convertingUuid,
    this.currentEntryId,
    TrackUI? playing,
  }) : _playing = playing,
       _onDevice = {
         for (final track in sampleLibrary.tracks)
           if (track.isDownloaded && track.uuidId != damagedUuid) track.uuidId,
       };

  final bool isOffline;

  /// The track with a damaged download.
  final String? damagedUuid;

  /// The track that the server is converting.
  final String? convertingUuid;

  /// The entry that the queue is at.
  final int? currentEntryId;

  /// The current track, which [play] changes.
  TrackUI? _playing;

  final Set<String> _onDevice;
  final _gone = <String>{};
  final _changes = StreamController<void>.broadcast();

  List<TrackUI> tracksOf(LibraryScope scope) => [
    for (final track in switch (scope) {
      TrackScope(:final track) => [track],
      TracksScope(:final tracks) => tracks,
      AlbumScope(:final albumId) => sampleLibrary.tracks.where(
        (track) => track.albumId == albumId,
      ),
      ArtistScope(:final artistId) => sampleLibrary.tracks.where(
        (track) => track.artistId == artistId,
      ),
    })
      if (!_gone.contains(track.uuidId)) track,
  ];

  /// Returns how many of the tracks of [scope] were not on the device yet.
  int addDownloads(LibraryScope scope) {
    final before = _onDevice.length;
    _onDevice.addAll(tracksOf(scope).map((track) => track.uuidId));
    _changes.add(null);
    return _onDevice.length - before;
  }

  void deleteDownloads(LibraryScope scope) {
    _onDevice.removeAll(tracksOf(scope).map((track) => track.uuidId));
    _changes.add(null);
  }

  /// The server deletes the tracks of [scope], as a sync tells.
  void removeFromLibrary(LibraryScope scope) {
    _gone.addAll(tracksOf(scope).map((track) => track.uuidId));
    _changes.add(null);
  }

  void play(TrackUI track) {
    _playing = track;
    _changes.add(null);
  }

  /// The first [limit] tracks of [album] in its order, now and after every
  /// change.
  Stream<List<TrackUI>> watchTracks(AlbumScope album, {required int limit}) =>
      _watch(
        () => [
          for (final track in tracksOf(album).take(limit))
            ?_trackNow(track.uuidId),
        ],
      );

  /// The artist [id], null while the library has none of their tracks.
  Stream<ArtistUI?> watchArtist(int id) =>
      _watch(() => _artistSummaryOf(ArtistScope(artistId: id))?.artist);

  /// What [read] finds in the lists of the library, now and after every change.
  Stream<T> watchLists<T>(T Function(SampleLists lists) read) =>
      _watch(() => read(_listsNow));

  /// All tracks of the library as they are, now and after every change.
  Stream<List<TrackUI>> watchLibrary() => _watch(() => _listsNow.tracks);

  Stream<T> _watch<T>(T Function() read) async* {
    yield read();
    yield* _changes.stream.map((_) => read());
  }

  SampleLists get _listsNow => SampleLists([
    for (final track in sampleLibrary.tracks) ?_trackNow(track.uuidId),
  ]);

  List<Override> get overrides => [
    browseRepositoryProvider.overrideWithValue(_ScenarioLibrary(this)),
    // A download is there at once, so none ever waits or runs.
    downloadManagerProvider.overrideWithValue(ScenarioDownloads()),
    offlineModeProvider.overrideWithBuild((_, _) => isOffline),
    syncLineProvider.overrideWithValue(const NoSyncLine()),
    libraryCatalogSyncedProvider.overrideWith((_) => true),
    currentTrackProvider.overrideWith((ref) {
      _follow(ref);
      return _playing;
    }),
    audioPlayWhenReadyProvider.overrideWith((ref) {
      _follow(ref);
      return _playing != null;
    }),
    libraryTrackProvider.overrideWith((ref, uuid) {
      _follow(ref);
      return Stream.value(_trackNow(uuid));
    }),
    albumSummaryProvider.overrideWith((ref, album) {
      _follow(ref);
      return Stream.value(summaryOf(album));
    }),
    artistSummaryProvider.overrideWith((ref, id) {
      _follow(ref);
      return Stream.value(_artistSummaryOf(ArtistScope(artistId: id)));
    }),
    albumDownloadCountsProvider.overrideWith((ref, id) {
      _follow(ref);
      return AsyncData(_countsOf(AlbumScope(artistId: 0, albumId: id)));
    }),
    artistDownloadCountsProvider.overrideWith((ref, id) {
      _follow(ref);
      return AsyncData(_countsOf(ArtistScope(artistId: id)));
    }),
    playbackAvailabilityProvider.overrideWith((ref, scope) {
      _follow(ref);
      final (:downloaded, :total) = _countsOf(scope);
      return PlaybackAvailability.of(
        offline: isOffline,
        downloaded: downloaded,
        total: total,
      );
    }),
    canPlayListProvider.overrideWith((ref, list) {
      _follow(ref);
      return switch (list) {
        QueryList(:final query) =>
          _listsNow.count(isOffline ? query.onlyDownloaded : query) > 0,
        RecentlyPlayedList() => !isOffline || _onDevice.isNotEmpty,
        RankingList() => null,
      };
    }),
    conversionAvailableProvider.overrideWith((ref, _) => !isOffline),
    conversionJobsProvider.overrideWithBuild(
      (_, _) => [
        if (convertingUuid case final uuid?)
          ConversionJob(
            jobId: 1,
            uuidId: uuid,
            targetCodec: 'opus',
            targetContainer: 'ogg',
            status: const ConversionRunning(),
          ),
      ],
    ),
    queuePlayerProvider.overrideWithBuild(
      (_, _) => AudioState(
        queue: QueueSlice(sessionId: 1, currentItemId: currentEntryId),
      ),
    ),
    libraryActionsProvider.overrideWith((_) => ScenarioLibraryActions(this)),
  ];

  void _follow(Ref ref) {
    final changes = _changes.stream.listen((_) => ref.invalidateSelf());
    ref.onDispose(() => unawaited(changes.cancel()));
  }

  ({int downloaded, int total}) _countsOf(LibraryScope scope) {
    final tracks = tracksOf(scope);
    return (
      downloaded: tracks.where((it) => _onDevice.contains(it.uuidId)).length,
      total: tracks.length,
    );
  }

  /// Null while the library has none of its tracks.
  AlbumSummary? summaryOf(AlbumScope scope) {
    final tracks = tracksOf(scope);
    if (tracks.isEmpty) return null;
    return AlbumSummary(
      album: sampleLibrary.albums.firstWhere((it) => it.id == scope.albumId),
      trackCount: tracks.length,
      duration: tracks.fold(0, (sum, track) => sum! + track.duration!),
      codec: tracks.first.codec,
      sampleRateHz: tracks.first.sampleRateHz,
      downloadedCount: _countsOf(scope).downloaded,
      downloadedBytes: null,
      downloadedQuality: null,
    );
  }

  ({ArtistUI artist, int albums, int singles})? _artistSummaryOf(
    ArtistScope scope,
  ) {
    final tracks = tracksOf(scope);
    if (tracks.isEmpty) return null;
    return (
      artist: sampleLibrary.artists.firstWhere((it) => it.id == scope.artistId),
      albums: {for (final track in tracks) ?track.albumId}.length,
      singles: tracks.where((it) => it.albumId == null).length,
    );
  }

  /// The track [uuid] with its download as it is now.
  TrackUI? _trackNow(String uuid) {
    if (_gone.contains(uuid)) return null;
    return sampleLibrary.withDownload(
      sampleLibrary.tracks.firstWhere((it) => it.uuidId == uuid),
      isDownloaded: _onDevice.contains(uuid),
      isDamaged: uuid == damagedUuid,
    );
  }
}

/// Reads an artist, a track, the tracks of an album and the lists of the
/// library from [ScenarioItems]. Anything else fails: the scenarios have it
/// from the providers that [ScenarioItems] overrides.
class _ScenarioLibrary implements BrowseRepository {
  _ScenarioLibrary(this._items);

  final ScenarioItems _items;

  @override
  Stream<List<TrackUI>> watchTracks({
    AlbumScope? album,
    int? limit,
    bool downloadedOnly = false,
  }) => _items.watchTracks(album!, limit: limit!);

  @override
  Stream<ArtistUI?> watchArtist(int id, {required bool downloadedArtFirst}) =>
      _items.watchArtist(id);

  @override
  Stream<List<ArtistUI>> watchArtistRows(
    ListQuery query, {
    int? limit,
    int offset = 0,
  }) => _items.watchLists(
    (lists) => lists.artists(query).skip(offset).take(limit!).toList(),
  );

  @override
  Stream<List<AlbumUI>> watchAlbumRows(
    ListQuery query, {
    int? limit,
    int offset = 0,
  }) => _items.watchLists(
    (lists) => lists.albums(query).skip(offset).take(limit!).toList(),
  );

  @override
  Stream<List<TrackUI>> watchTrackRows(
    ListQuery query, {
    int? limit,
    int offset = 0,
  }) => _items.watchLists(
    (lists) => lists.songs(query).skip(offset).take(limit!).toList(),
  );

  @override
  Stream<List<RecentlyAddedItem>> watchRecentlyAdded(
    ListQuery query, {
    int? limit,
    int offset = 0,
  }) => _items.watchLists(
    (lists) => lists.recentlyAdded(query).skip(offset).take(limit!).toList(),
  );

  @override
  Stream<int> watchCount(ListQuery query) =>
      _items.watchLists((lists) => lists.count(query));

  @override
  Stream<Map<int, ArtistFacts>> watchArtistFacts(
    Iterable<int> artistIds, {
    bool downloadedOnly = false,
  }) => _items.watchLists(
    (lists) => lists.facts(artistIds, downloadedOnly: downloadedOnly),
  );

  @override
  Future<List<TrackUI>> getTracksForScope(
    LibraryScope scope, {
    required bool offline,
  }) async => _items.tracksOf(scope);

  @override
  Future<TrackUI?> getTrack(String uuidId) async => _items._trackNow(uuidId);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Says that all it is asked to play was accepted, and changes the downloads
/// and, for a track pressed in a list, the current track of [ScenarioItems].
class ScenarioLibraryActions implements LibraryActionControls {
  ScenarioLibraryActions(this._items);

  static const _started = Accepted(1);

  final ScenarioItems _items;

  @override
  Future<PlaybackOutcome> play(
    LibraryScope scope, {
    bool downloadedOnly = false,
  }) async => _started;

  @override
  Future<PlaybackOutcome> shuffle(
    CollectionScope collection, {
    bool downloadedOnly = false,
  }) async => _started;

  @override
  Future<PlaybackOutcome> startPicked(
    PickedStart start,
    Future<List<TrackUI>> Function() readPicked,
  ) async {
    final tracks = TracksScope(await readPicked());
    return switch (start) {
      PickedStart.play => play(tracks),
      PickedStart.playNext => playNext(tracks),
      PickedStart.addToQueue => addToQueue(tracks),
    };
  }

  @override
  Future<PlaybackOutcome> playNext(
    LibraryScope scope, {
    bool downloadedOnly = false,
  }) async {
    final tracks = _items.tracksOf(scope);
    return Accepted(
      1,
      addition: PlaysNext(
        PlayNextReceipt(
          sessionId: 1,
          itemIds: [for (final (index, _) in tracks.indexed) 100 + index],
        ),
        title: tracks.length == 1 ? tracks.single.title : null,
        playingTitle: sampleLibrary.playing.title,
      ),
    );
  }

  @override
  Future<PlaybackOutcome> addToQueue(
    LibraryScope scope, {
    bool downloadedOnly = false,
  }) async {
    final tracks = _items.tracksOf(scope);
    return Accepted(
      1,
      addition: AddedToQueue(
        count: tracks.length,
        title: tracks.length == 1 ? tracks.single.title : null,
      ),
    );
  }

  @override
  Future<void> undoPlayNext(PlayNextReceipt receipt) async {}

  @override
  Future<PlaybackOutcome> playFromList(
    List<TrackUI> tracks,
    int startIndex, {
    required String source,
  }) async {
    _items.play(tracks[startIndex]);
    return _started;
  }

  @override
  Future<PlaybackOutcome> playList(PlayableList list) async => _started;

  @override
  Future<PlaybackOutcome> shuffleList(PlayableList list) async => _started;

  @override
  Future<PlaybackOutcome> playFrom(ListQuery query, TrackUI track) async {
    _items.play(track);
    return _started;
  }

  @override
  Future<DownloadResult?> download(LibraryScope scope) async =>
      (queued: _items.addDownloads(scope), underWay: 0);

  @override
  Future<DownloadResult?> downloadAtQuality(
    LibraryScope scope,
    String quality,
  ) => download(scope);

  @override
  Future<void> deleteDownloads(LibraryScope scope) async =>
      _items.deleteDownloads(scope);
}
