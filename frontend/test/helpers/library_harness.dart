import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/app/confirm_prompt.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/conversion_job.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/playback/media_token_binding.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/playable_list_repository.dart';
import 'package:frontend/services/conversion/conversion_jobs_provider.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/last_syncs.dart';
import 'package:frontend/services/library_actions.dart';
import 'package:riverpod/misc.dart' show Override, ProviderListenable;
import 'package:shared_preferences/shared_preferences.dart';

import '../repositories/catalog_seed.dart';
import 'activity_fakes.dart';
import 'fake_library_actions.dart';
import 'logged_failures.dart';
import 'queued_destinations.dart';
import 'recording_queue_player.dart';
import 'run_async_until.dart';
import 'server_binding.dart';
import 'stub_track_sync.dart';
import 'sync_tombstone.dart';
import 'test_container.dart';
import 'test_database.dart';
import 'test_offline.dart';

/// The model as a view model meets it: the product's own reads of a small
/// library, which [seed] writes, with the connection, the sync, the downloads,
/// the conversions, the player and the library's actions faked.
abstract class LibraryHarness {
  LibraryHarness({required bool offline}) : _offline = TestOffline(offline);

  final TestOffline _offline;
  final _isServerBlocked = testValue(false);
  final db = testDatabase();
  final actions = FakeLibraryActions();
  final player = RecordingQueuePlayer();
  final conversions = FakeConversionJobs();
  final sync = RecordingTrackSync();
  final _downloadVersion = testValue(0);
  final failures = LoggedFailures();

  late final container = testContainer(
    db: db,
    overrides: [
      offlineModeProvider.overrideWith(() => _offline),
      streamsUnavailableNowProvider.overrideWith(
        (ref) => ref.watch(offlineModeProvider) || ref.watch(_isServerBlocked),
      ),
      trackSyncProvider.overrideWith(() => sync),
      downloadStatusVersionProvider.overrideWith(
        (ref) => Stream.value(ref.watch(_downloadVersion)),
      ),
      conversionJobsProvider.overrideWith(() => conversions),
      actionsOverride,
      queuePlayerProvider.overrideWith(() => player),
      failures.override,
      ...overrides,
    ],
  );

  /// The actions that the view models call: [actions], unless a subclass runs
  /// the product's own.
  Override get actionsOverride =>
      libraryActionsProvider.overrideWithValue(actions);

  /// What a subclass fakes beside the above.
  List<Override> get overrides;

  Future<void> seed(CatalogSeed seed);

  /// Seeds the library, and builds what a test sets before it sets it.
  Future<void> start() async {
    SharedPreferences.setMockInitialValues({});
    await seed(CatalogSeed(db));
    container
      ..listen(offlineModeProvider, (_, _) {})
      ..listen(conversionJobsProvider, (_, _) {})
      ..listen(trackSyncProvider, (_, _) {});
    await container.read(trackSyncProvider.future);
  }

  /// The first state of [provider] that [matches]. Fails with the last state,
  /// as [describe] writes it, when none does, and at once when the provider
  /// cannot be built.
  Future<S> firstState<S>(
    ProviderListenable<S> provider,
    bool Function(S state) matches, {
    required String Function(S? state) describe,
  }) {
    S? last;
    final threw = Completer<S>();
    final shown = waitForEmission<S>(
      subscribe: (onValue) => container
          .listen(
            provider,
            (_, state) => onValue(last = state),
            fireImmediately: true,
            onError: (error, stack) {
              if (!threw.isCompleted) threw.completeError(error, stack);
            },
          )
          .close,
      matches: matches,
    );
    return Future.any([threw.future, shown]).timeout(
      const Duration(seconds: 10),
      onTimeout: () => fail('It stayed at ${describe(last)}'),
    );
  }

  /// The question that opens after [press].
  Future<ConfirmPrompt> questionAfter(FutureOr<void> Function() press) async {
    final before = container.read(activePromptProvider);
    await press();
    final question = await firstState(
      activePromptProvider,
      (prompt) => prompt != null && !identical(prompt, before),
      describe: (prompt) => 'the question ${prompt?.title}',
    );
    return question!;
  }

  Future<TrackScope> track(String uuid) async => TrackScope(
    (await container.read(browseRepositoryProvider).getTrack(uuid))!,
  );

  List<Destination> get destinations => queuedDestinations(container);

  /// The tracks of the list that was started last, in its order.
  Future<List<String>?> startedTracks() => container
      .read(playableListRepositoryProvider)
      .trackUuids(actions.lists.last, downloadedOnly: false);

  void goOffline() => _offline.set(true);

  void goOnline() => _offline.set(false);

  /// The server gives this device nothing, or something again, while the app
  /// is online.
  set isServerBlocked(bool value) =>
      container.read(_isServerBlocked.notifier).set(value);

  /// A download of [uuid] ends well.
  Future<void> finishDownload(String uuid, {String? quality}) => _onDownload(
    uuid,
    TracksCompanion(
      filePath: Value('/local/$uuid.flac'),
      downloadedQuality: Value(quality),
      damagedFilePath: const Value(null),
    ),
  );

  /// The file of [uuid] is deleted from this device.
  Future<void> removeDownload(String uuid) => _onDownload(
    uuid,
    const TracksCompanion(
      filePath: Value(null),
      fileSizeBytes: Value(null),
      downloadedQuality: Value(null),
    ),
  );

  Future<void> _onDownload(String uuid, TracksCompanion change) async {
    await _writeTrack(uuid, change);
    final version = container.read(_downloadVersion);
    container.read(_downloadVersion.notifier).set(version + 1);
  }

  /// The file of [uuid] turns out damaged.
  Future<void> damage(String uuid) => _writeTrack(
    uuid,
    TracksCompanion(damagedFilePath: Value('/local/$uuid.flac')),
  );

  Future<void> _writeTrack(String uuid, TracksCompanion change) =>
      (db.update(db.tracks)..where((t) => t.uuidId.equals(uuid))).write(change);

  /// A sync changes what the library says of [uuid].
  Future<void> writeMetadata(String uuid, TrackmetadataCompanion change) =>
      (db.update(
        db.trackmetadata,
      )..where((t) => t.uuidId.equals(uuid))).write(change);

  /// A sync puts [album], which keeps its id, and its tracks under [artist].
  Future<void> giveAlbumTo(ArtistScope artist, AlbumScope album) =>
      db.transaction(() async {
        final artistId = Value(artist.artistId);
        await (db.update(db.albums)..where((a) => a.id.equals(album.albumId)))
            .write(AlbumsCompanion(artistId: artistId));
        await (db.update(db.trackmetadata)
              ..where((t) => t.albumId.equals(album.albumId)))
            .write(TrackmetadataCompanion(artistId: artistId));
      });

  /// A complete sync of the library has ended well on this device.
  Future<void> recordCompleteSync() async {
    await seedTestBinding(db, reconciled: true);
    await container
        .read(lastSyncsProvider.notifier)
        .start(SyncJob.library)
        .endedWell();
  }

  /// The first complete sync of the library ends.
  Future<void> endFirstSync() async {
    await recordCompleteSync();
    sync.set(const TrackSyncState());
  }

  /// A sync takes [uuids] out of the library.
  Future<void> removeFromLibrary(List<String> uuids) async {
    await applySyncTombstone(db, uuids);
    sync.set(const TrackSyncState(isSyncing: true));
    sync.set(const TrackSyncState());
  }
}

/// A conversion of the track [uuid].
ConversionJob conversionOf(
  String uuid, {
  required int jobId,
  ConversionStatus status = const ConversionRunning(),
}) => ConversionJob(
  jobId: jobId,
  uuidId: uuid,
  targetCodec: 'opus',
  targetContainer: 'ogg',
  status: status,
);
