import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/features/artist/artist.dart';
import 'package:frontend/models/app_info.dart';
import 'package:frontend/models/conversion_job.dart';
import 'package:frontend/models/history_intent.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/audio_dependencies.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/playback/audio_state.dart';
import 'package:frontend/playback/playback_requests.dart';
import 'package:frontend/playback/queue_player.dart';
import 'package:frontend/providers/cover_art_cache_manager.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/browse_repository.dart';
import 'package:frontend/services/activity/activity_registration.dart';
import 'package:frontend/services/app_info_service.dart';
import 'package:frontend/services/app_lifecycle_service.dart';
import 'package:frontend/services/conversion/conversion_jobs_provider.dart';
import 'package:frontend/services/download_manager.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/local_cover_art_store.dart';
import 'package:frontend/ui/session_controller.dart';

import '../helpers/no_server_api.dart';
import '../helpers/signed_in_app.dart';
import '../helpers/stub_track_sync.dart';
import '../helpers/test_offline.dart';
import 'fake_session_controls.dart';

export '../helpers/pump_app.dart' show teardownTree;

/// The id of the artist whose page is shown.
int shownArtistId(WidgetTester tester) =>
    tester.widget<ArtistPage>(find.byType(ArtistPage)).artist.artistId;

/// Shared fixtures for the root browse-page (filter chip + in-page search)
/// widget tests. Everything runs against a real in-memory drift DB with FTS
/// rebuilt; only network/audio-bound providers are replaced.

class EmptyConversionJobs extends ConversionJobsNotifier {
  @override
  List<ConversionJob> build() => const [];
}

/// Records play calls instead of driving the real audio stack.
class RecordingAudio extends QueuePlayer {
  final List<Map<String, Object?>> calls = [];

  /// Click intents of the requests recorded in [calls], in order.
  final List<HistoryIntent?> intents = [];

  /// The transport commands, oldest first. They change nothing.
  final transport = <String>[];

  @override
  AudioState build() => const AudioState();

  @override
  Future<void> togglePlayPause() async => transport.add('toggle');

  @override
  Future<void> skipNext() async => transport.add('next');

  /// Show [track] as the (paused) current track, so the mini player and the
  /// full player can open in widget tests.
  void showTrack(TrackUI track) => state = AudioState(
    playback: PlaybackSlice(currentTrack: track, status: PlayerStatus.paused),
    queue: const QueueSlice(),
  );

  /// Shows [track] playing, as the third of a queue in which [following] tracks
  /// come after it.
  void showPlaying(TrackUI track, {required int following}) =>
      state = AudioState(
        playback: PlaybackSlice(
          currentTrack: track,
          status: PlayerStatus.playing,
          playWhenReady: true,
          position: const Duration(seconds: 108),
        ),
        queue: QueueSlice(
          sessionId: 1,
          currentItemId: 3,
          currentPlayPosition: 2,
          totalCount: following + 3,
        ),
      );
}

/// Records submitted playback requests into [audio]'s calls in its call
/// format (LibraryActions submits requests) and their intents.
class RecordingRequests extends PlaybackRequests {
  RecordingRequests(super.ref, this.audio);
  final RecordingAudio audio;

  @override
  Future<PlaybackOutcome> submit(PlaybackRequest request) async {
    if (request is ReadFirst) {
      try {
        return await submit(await request.read());
      } on NothingToPlay catch (nothing) {
        return nothing.outcome;
      }
    }
    audio.intents.add(request.intent);
    audio.calls.add(switch (request) {
      PlayList() => {
        'method': 'playFromTrackList',
        'uuids': request.uuids,
        'uuid': request.uuids[request.startIndex],
        'sourceType': request.source.sourceType,
      },
      Enqueue() => {
        'method': request.position == EnqueuePosition.next
            ? 'playNext'
            : 'addToQueue',
        'uuids': request.uuids,
      },
      PlayCollection() => {
        'method': 'playCollection',
        'collection': request.collection,
        'uuids': request.uuids,
        'shuffle': request.shuffle,
      },
      PlaySelection() => {'method': 'playSelection', 'uuids': request.uuids},
      ReadFirst() => throw StateError('read above'),
      PlayWholeList() => {
        'method': 'playWholeList',
        'uuids': request.uuids,
        'sourceType': request.source.sourceType,
        'shuffle': request.shuffle,
      },
    });
    return const Accepted(1);
  }
}

/// Builds the provider scope used by the browse-page tests. Holds the real
/// [DownloadManager] (on a temp dir) so tests can delete a download through
/// the production path, which bumps `downloadStatusVersionProvider`.
class BrowseHarness {
  BrowseHarness._(
    this.db,
    this.tempDir,
    this.coverStore,
    this.manager,
    this._ownsDirectory,
  );

  final AppDatabase db;
  final Directory tempDir;
  final LocalCoverArtStore coverStore;
  final DownloadManager manager;

  /// A wrap in a new scope takes a new one.
  RecordingAudio audio = RecordingAudio();
  final bool _ownsDirectory;
  late TestOffline offline;

  /// Makes the library sync of what is wrapped from now on.
  TrackSyncNotifier Function() makeSync = StubTrackSync.new;

  /// With [directory] the harness borrows it: [dispose] leaves it in place
  /// and empties it, so the next case starts from an empty directory.
  /// Without one the harness makes its own and [dispose] deletes it.
  static Future<BrowseHarness> create(
    AppDatabase db, {
    Directory? directory,
  }) async {
    final tempDir =
        directory ?? await Directory.systemTemp.createTemp('browse-harness');
    final coverStore = await LocalCoverArtStore.create(
      directoryProvider: () async => tempDir,
      apiClient: noServerApi(),
    );
    final manager = DownloadManager(
      db: db,
      coverArtStore: coverStore,
      directoryProvider: () async => tempDir,
      apiClient: noServerApi(),
    );
    return BrowseHarness._(db, tempDir, coverStore, manager, directory == null);
  }

  Future<void> dispose() async {
    if (!await tempDir.exists()) return;
    if (_ownsDirectory) {
      await tempDir.delete(recursive: true);
      return;
    }
    await for (final entry in tempDir.list()) {
      await entry.delete(recursive: true);
    }
  }

  /// Like [wrap], for a page that opens other pages: [page] is in the tabs of
  /// the signed-in app, without the bars of the frame. Without a [page] it is
  /// the whole frame.
  Widget wrapSignedIn(
    Widget? page, {
    bool offline = false,
    BrowseRepository? repository,
    List<Override> overrides = const [],
  }) => wrap(
    page == null ? signedInApp() : signedInAppWith(page),
    offline: offline,
    repository: repository,
    overrides: [
      sessionControlsProvider.overrideWithValue(FakeSessionControls()),
      ...overrides,
    ],
  );

  /// [repository] replaces the real one (e.g. to make search fail), [covers]
  /// the cover cache that loads nothing. The activity feed has no sources,
  /// unless [hasActivities]: then it has those of the app.
  Widget wrap(
    Widget child, {
    bool offline = false,
    AppInfo appInfo = const AppInfo(),
    BrowseRepository? repository,
    CoverArtCacheManager? covers,
    bool hasActivities = false,
    List<Override> overrides = const [],
  }) {
    this.offline = TestOffline(offline);
    return ProviderScope(
      overrides: [
        databaseProvider.overrideWithValue(db),
        coverArtCacheProvider.overrideWithValue(
          covers ?? CoverArtCacheManager.noop(),
        ),
        localCoverArtStoreProvider.overrideWithValue(coverStore),
        downloadManagerProvider.overrideWithValue(manager),
        offlineModeProvider.overrideWith(() => this.offline),
        trackSyncProvider.overrideWith(() => makeSync()),
        appInfoProvider.overrideWith((ref) async => appInfo),
        appLifecycleAtStartProvider.overrideWithValue(
          AppLifecycleState.resumed,
        ),
        conversionJobsProvider.overrideWith(EmptyConversionJobs.new),
        if (!hasActivities) activitySourcesProvider.overrideWithValue(const []),
        queuePlayerProvider.overrideWith(() => audio),
        // The real one makes an engine.
        playingSoundProvider.overrideWithBuild((_, _) => null),
        playbackRequestsProvider.overrideWith(
          (ref) => RecordingRequests(ref, audio),
        ),
        if (repository != null)
          browseRepositoryProvider.overrideWithValue(repository),
        ...overrides,
      ],
      child: MaterialApp(debugShowCheckedModeBanner: false, home: child),
    );
  }
}
