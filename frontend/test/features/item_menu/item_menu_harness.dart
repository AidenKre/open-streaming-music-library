import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/features/item_menu/item_menu_viewmodel.dart';
import 'package:frontend/models/app/confirm_prompt.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/conversion_job.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/providers/conversion_available_provider.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/capabilities.dart';
import 'package:frontend/services/conversion/conversion_jobs_provider.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/library_actions.dart';
import 'package:riverpod/riverpod.dart';

import '../../helpers/activity_fakes.dart';
import '../../helpers/fake_library_actions.dart';
import '../../helpers/recording_queue_player.dart';
import '../../helpers/run_async_until.dart';
import '../../helpers/stub_track_sync.dart';
import '../../helpers/sync_tombstone.dart';
import '../../helpers/test_container.dart';
import '../../helpers/test_database.dart';
import '../../helpers/test_offline.dart';
import '../../repositories/catalog_seed.dart';

const air = AlbumScope(artistId: 4, albumId: 9);
const moth = AlbumScope(artistId: 4, albumId: 7);
const singles = AlbumScope(artistId: 4, albumId: 12);
const ann = ArtistScope(artistId: 4);
const bo = ArtistScope(artistId: 9);

/// Item menus over a small library. Ann (4) has the album Air (9) with the 12
/// tracks a1 to a12, of which 3 are on the device, the album Moth (7) with the
/// track m1, and the singles s1, on the device, and s2. Bo (9) has the album
/// Zed (4) with the track z1. So an album and an artist share each of the ids
/// 4 and 9, with other counts.
class ItemMenuHarness {
  ItemMenuHarness._({required bool offline, required TargetPlatform platform})
    : _offline = TestOffline(offline),
      _platform = platform;

  static Future<ItemMenuHarness> create({
    bool offline = false,
    TargetPlatform platform = TargetPlatform.iOS,
  }) async {
    final harness = ItemMenuHarness._(offline: offline, platform: platform);
    await harness._seed();
    await harness._start();
    return harness;
  }

  final TargetPlatform _platform;
  final TestOffline _offline;
  final db = testDatabase();
  final actions = FakeLibraryActions();
  final player = RecordingQueuePlayer();
  final conversions = FakeConversionJobs();
  final _sync = RecordingTrackSync();
  final _downloadVersion = NotifierProvider<TestValue<int>, int>(
    () => TestValue(0),
  );

  /// The codec the server converts from is that of the tracks a1 to a12.
  late final container = testContainer(
    db: db,
    overrides: [
      offlineModeProvider.overrideWith(() => _offline),
      capabilitiesProvider.overrideWithValue(Capabilities(platform: _platform)),
      trackSyncProvider.overrideWith(() => _sync),
      downloadStatusVersionProvider.overrideWith(
        (ref) => Stream.value(ref.watch(_downloadVersion)),
      ),
      conversionJobsProvider.overrideWith(() => conversions),
      conversionAvailableProvider.overrideWith((ref, codec) => codec == 'flac'),
      libraryActionsProvider.overrideWithValue(actions),
      queuePlayerProvider.overrideWith(() => player),
    ],
  );

  Future<void> _seed() async {
    final seed = CatalogSeed(db);
    await seed.artist(4, 'Ann');
    await seed.artist(9, 'Bo');
    await seed.album(9, artistId: 4, name: 'Air', year: 1999);
    await seed.album(7, artistId: 4, name: 'Moth');
    await seed.album(12, artistId: 4, year: 2021, single: true);
    await seed.album(4, artistId: 9, name: 'Zed');
    for (var n = 1; n <= 12; n++) {
      await seed.track(
        'a$n',
        title: n == 1 ? 'Night Drive' : null,
        artistId: 4,
        artistName: 'Ann',
        albumId: 9,
        albumName: 'Air',
        trackNumber: n,
        art: n == 1 ? 31 : null,
        codec: 'flac',
        downloaded: n <= 3,
      );
    }
    await seed.track('m1', artistId: 4, albumId: 7, codec: 'mp3');
    await seed.track('s1', artistId: 4, albumId: 12, downloaded: true);
    await seed.track('s2', artistId: 4, albumId: 12, trackNumber: 2);
    await seed.track('z1', artistId: 9, albumId: 4);
  }

  /// Builds what the test sets, before it sets it.
  Future<void> _start() async {
    container
      ..listen(offlineModeProvider, (_, _) {})
      ..listen(conversionJobsProvider, (_, _) {})
      ..listen(trackSyncProvider, (_, _) {});
    await container.read(trackSyncProvider.future);
  }

  Future<TrackScope> track(String uuid) async => TrackScope(
    (await container.read(browseRepositoryProvider).getTrack(uuid))!,
  );

  Future<ItemMenuSubject> song(String uuid) async =>
      LibraryItemSubject(await track(uuid));

  Future<ItemMenuSubject> entry(int id, String uuid) async =>
      QueueEntrySubject(entryId: id, scope: await track(uuid));

  ItemMenuCommands commands(ItemMenuSubject subject) =>
      container.read(itemMenuCommandsProvider(subject));

  /// The first state of the menu of [subject] that [matches]. Fails with the
  /// last state when none does, and at once when the menu cannot be built.
  Future<ItemMenuState> shows(
    ItemMenuSubject subject,
    bool Function(ItemMenuState state) matches,
  ) {
    ItemMenuState? last;
    final threw = Completer<ItemMenuState>();
    final shown = waitForEmission<ItemMenuState>(
      subscribe: (onValue) => container
          .listen(
            itemMenuStateProvider(subject),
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
      onTimeout: () => fail('The menu stayed at ${_describe(last)}'),
    );
  }

  /// Opens the menu of [subject] and presses its action [kind] once that is on.
  /// The menu is taken away at once, as a view does when it closes.
  Future<void> press(ItemMenuSubject subject, ItemActionKind kind) async {
    final menu = container.listen(itemMenuStateProvider(subject), (_, _) {});
    await shows(
      subject,
      (state) => state.actions.any((a) => a.kind == kind && !a.isOff),
    );
    commands(subject).pressAction(kind);
    menu.close();
    await container.pump();
  }

  /// The question that is open after [press].
  Future<ConfirmPrompt> question(ItemMenuSubject subject) async {
    await press(subject, ItemActionKind.deleteDownload);
    // Read into a variable: in the return of an async function Dart reads the
    // provider as a FutureOr, which Riverpod answers with null.
    final prompt = container.read(activePromptProvider);
    return prompt!;
  }

  /// Every call the menu made on the model, whatever piece it was made on.
  List<String> get calls => [
    ...actions.calls,
    ...player.calls,
    for (final jobId in conversions.cancelled) 'cancel job $jobId',
  ];

  List<Destination> get destinations => [
    for (final queued in container.read(effectsQueueProvider))
      if (queued.effect case DestinationEffect(:final destination)) destination,
  ];

  void goOffline() => _offline.set(true);

  /// A download of [uuid] ends well.
  Future<void> finishDownload(String uuid) async {
    await _writeTrack(
      uuid,
      TracksCompanion(filePath: Value('/local/$uuid.flac')),
    );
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

  /// A sync takes [uuids] out of the library.
  Future<void> removeFromLibrary(List<String> uuids) async {
    await applySyncTombstone(db, uuids);
    _sync.set(const TrackSyncState(isSyncing: true));
    _sync.set(const TrackSyncState());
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

String _describe(ItemMenuState? state) => state == null
    ? 'nothing'
    : '${state.head?.title}, ${state.head?.subtitle}, '
          'cover ${state.head?.coverArtId}, open: ${state.isOpen}, '
          '${[for (final action in state.actions) action.kind.name]}';
