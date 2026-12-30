import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/features/upload_review/upload_review_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/app_info.dart';
import 'package:frontend/models/audio_preview.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/failure_log.dart';
import 'package:frontend/playback/preview_player.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/app_info_service.dart';
import 'package:frontend/services/edit_outbox.dart';
import 'package:frontend/services/session_service.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_review.dart';
import 'package:frontend/services/uploads/uploads_overview.dart';
import 'package:frontend/services/uploads/uploads_overview_provider.dart';
import 'package:riverpod/misc.dart' show ProviderListenable;
import 'package:riverpod/riverpod.dart';

import '../../helpers/activity_fakes.dart';
import '../../helpers/duplicate_check_fixtures.dart';
import '../../helpers/fake_clock.dart';
import '../../helpers/fake_upload_review.dart';
import '../../helpers/library_suggestions.dart';
import '../../helpers/preview_harness.dart';
import '../../helpers/run_async_until.dart';
import '../../helpers/stub_track_sync.dart';
import '../../helpers/test_container.dart';
import '../../helpers/test_offline.dart';
import '../../helpers/upload_intent_record.dart';

export 'package:frontend/features/upload_review/upload_review_viewmodel.dart';
export 'package:frontend/models/app/destination.dart' show OpenUploadReview;
export 'package:frontend/models/app/load_status.dart';

/// The file [uuid]: 'u1' is named 'u1.flac' and has the title 'Old u1'.
UploadItem file(
  String uuid, {
  String batch = 'b-1',
  String state = 'review_ready',
  int version = 1,
  bool? takesTags = true,
  String? holdReason,
  String? track,
  List<Map<String, dynamic>> matches = const [],
  List<Map<String, dynamic>>? conflicts,
}) => reviewItem(
  uuid,
  batchUuid: batch,
  state: state,
  version: version,
  tagWriteSupported: takesTags,
  holdReason: holdReason,
  result: track,
  check: duplicateCheckJson(matches: matches),
  conflicts: conflicts,
  detected: {
    'v': 1,
    'tags': {'title': 'Old $uuid', 'year': 1999},
  },
);

/// The server cannot be reached.
final noConnection = NetworkException('off', attemptsMade: 1);

/// The review page over a model whose files, answers and failures the test
/// sets. The preview, the library sync, the connection and what the app knows
/// of the server and of the uploads are faked too.
class UploadReviewHarness {
  UploadReviewHarness({
    List<UploadItem> files = const [],
    OpenUploadReview? opened,
    bool offline = false,
  }) : opened = opened ?? OpenUploadReview(batchUuid: 'b-1'),
       offline = TestOffline(offline) {
    review.snap = files;
    for (final file in files) {
      review.server[file.itemUuid] = file;
    }
    container.listen(trackSyncProvider, (_, _) {});
    addTearDown(() => unawaited(_stateChanges?.close()));
  }

  /// The page that the state, the commands and the waits are of.
  OpenUploadReview opened;
  final TestOffline offline;
  final review = FakeUploadReview();
  final sync = RecordingTrackSync();
  final player = RecordedPreview();
  final library = LibrarySuggestions();

  /// What each watch of the uploads' states was asked for, oldest first.
  final watchedBatches = <List<String>>[];

  /// The tracks of the library that are watched now.
  final watchedTracks = <String>{};
  final _states = <String, UploadIntentRecord>{};
  StreamController<List<UploadIntentRecord>>? _stateChanges;
  final _overview = testValue<UploadsOverview?>(uploadsOverview(const []));
  final _blocked = testValue(ServerBlockedReason.none);
  final _tracks = testValue(const <String, TrackUI>{});
  ProviderSubscription<Object?>? _page;

  late final ProviderContainer container = testContainer(
    clock: FakeClock(),
    overrides: [
      offlineModeProvider.overrideWith(() => offline),
      trackSyncProvider.overrideWith(() => sync),
      uploadReviewProvider.overrideWithValue(review),
      uploadReviewIntentsProvider.overrideWithValue((batches) {
        watchedBatches.add(batches);
        unawaited(_stateChanges?.close());
        return (_stateChanges = StreamController()).stream;
      }),
      uploadsOverviewProvider.overrideWith((ref) => ref.watch(_overview)),
      serverBlockedProvider.overrideWith((ref) => ref.watch(_blocked)),
      appInfoProvider.overrideWith((ref) async => const AppInfo()),
      previewPlayerProvider.overrideWith(() => player),
      editOutboxProvider.overrideWithValue(library),
      failureLogProvider.overrideWithValue(
        (message, {name = '', error, stackTrace}) {},
      ),
      libraryTrackProvider.overrideWith((ref, uuid) {
        watchedTracks.add(uuid);
        ref.onDispose(() => watchedTracks.remove(uuid));
        return Stream.value(ref.watch(_tracks)[uuid]);
      }),
    ],
  );

  late final _navigation = container.read(navigationCommandsProvider);

  UploadReviewCommands get commands =>
      container.read(uploadReviewCommandsProvider(opened));
  UploadReviewState get state =>
      container.read(uploadReviewStateProvider(opened));
  DuplicateChoicesCommands get choices =>
      container.read(duplicateChoicesCommandsProvider(opened));
  DuplicateChoices get choicesState =>
      container.read(duplicateChoicesProvider(opened));

  /// The file on screen, as its buttons name it.
  ShownFile get shown => state.file!.shown;
  String? get fileOnScreen => state.file?.shown.itemUuid;

  set overview(UploadsOverview value) =>
      container.read(_overview.notifier).set(value);
  set blocked(ServerBlockedReason value) =>
      container.read(_blocked.notifier).set(value);
  set libraryTracks(List<TrackUI> tracks) => container
      .read(_tracks.notifier)
      .set({for (final track in tracks) track.uuidId: track});

  List<Destination> get destinations => [
    for (final queued in container.read(effectsQueueProvider))
      if (queued.effect case DestinationEffect(:final destination)) destination,
  ];

  /// Opens the page and draws it.
  void open() {
    _navigation.open(opened);
    draw();
  }

  void draw() =>
      _page = container.listen(duplicateChoicesProvider(opened), (_, _) {});

  /// Another page covers this one, which is not drawn any more.
  void cover() {
    _navigation.open(const OpenManageLibrary());
    _page?.close();
  }

  /// Back to this page.
  void uncover() {
    draw();
    final navigation = container.read(navigationProvider);
    _navigation.close(navigation.openPagesOf(navigation.tab).last);
  }

  /// Shows [page] on [tab], where it is opened first unless it is open. The
  /// page shown before stays open and is not drawn any more.
  Future<UploadReviewState> switchesTo(OpenUploadReview page, ShellTab tab) {
    _page?.close();
    opened = page;
    container.read(navigationProvider).isOpen(page)
        ? _navigation.selectTab(tab)
        : _navigation.open(page, tab: tab);
    draw();
    return shows((state) => state.status is! LoadingStatus);
  }

  void close() {
    final navigation = container.read(navigationProvider);
    _navigation.close(navigation.openPagesOf(navigation.tab).last);
    _page?.close();
  }

  /// Opens the page and waits until its files are read.
  Future<UploadReviewState> opens() {
    open();
    return shows((state) => state.status is! LoadingStatus);
  }

  Future<UploadReviewState> shows(
    bool Function(UploadReviewState state) matches,
  ) => _first(uploadReviewStateProvider(opened), matches);

  Future<UploadReviewState> showsFile(String uuid) =>
      shows((state) => state.file?.shown.itemUuid == uuid);

  Future<DuplicateChoices> offers(
    bool Function(DuplicateChoices state) matches,
  ) => _first(duplicateChoicesProvider(opened), matches);

  /// Fails with the last state when none [matches], and at once when the
  /// provider cannot be built.
  Future<S> _first<S>(
    ProviderListenable<S> provider,
    bool Function(S state) matches,
  ) {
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
      onTimeout: () => fail('It stayed at $last'),
    );
  }

  /// The server has [file] now, and this device has heard of its state.
  void change(UploadItem file, {String? errorCode}) {
    review.server[file.itemUuid] = file;
    review.snap = [
      for (final old in review.snap) old.itemUuid == file.itemUuid ? file : old,
    ];
    hear(file, errorCode: errorCode);
  }

  /// This device hears of the state of [file]; the review reads nothing new.
  void hear(UploadItem file, {String? errorCode}) {
    _states[file.itemUuid] = intentRecord(
      file.itemUuid,
      batchUuid: file.batchUuid,
      state: file.rawState,
      lastErrorCode: errorCode,
      expectedLength: 3,
      expectedSha256: 'ab' * 32,
    );
    _stateChanges!.add([..._states.values]);
  }
}

/// A preview that plays at once, and keeps what it was asked for.
class RecordedPreview extends SettablePreviewPlayer {
  final asked = <String>[];
  Completer<void>? _closed;

  /// What is loaded; null while there is no preview.
  PreviewSource? get shown => state.source;

  /// Completes when the preview is closed next.
  Future<void> closed() => (_closed = Completer<void>()).future;

  @override
  Future<void> play(PreviewSource source) async {
    asked.add(switch (source) {
      StagedUploadPreview(:final itemUuid) => 'play file $itemUuid',
      LibraryTrackPreview(:final trackUuid) => 'play track $trackUuid',
    });
    show(source, PreviewStatus.playing);
  }

  @override
  Future<void> pause() async {
    asked.add('pause');
    show(state.source, PreviewStatus.paused);
  }

  @override
  Future<void> resume() async {
    asked.add('resume');
    show(state.source, PreviewStatus.playing);
  }

  @override
  Future<void> close() async {
    if (!ref.mounted) return;
    show(null, PreviewStatus.idle);
    _closed?.complete();
    _closed = null;
  }
}
