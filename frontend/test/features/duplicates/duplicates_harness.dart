import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/library_tools_api.dart';
import 'package:frontend/features/duplicates/duplicates_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/duplicate_pair_status.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/media_token_binding.dart';
import 'package:frontend/playback/preview_player.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/clock.dart';
import 'package:frontend/services/deletion/delete_jobs_manager.dart';
import 'package:frontend/services/deletion/delete_jobs_wiring.dart';
import 'package:frontend/services/feature_providers.dart';
import 'package:frontend/services/session_service.dart';
import 'package:riverpod/misc.dart' show ProviderListenable;
import 'package:riverpod/riverpod.dart';

import '../../helpers/activity_fakes.dart';
import '../../helpers/fake_duplicates_server.dart';
import '../../helpers/preview_harness.dart';
import '../../helpers/queued_destinations.dart';
import '../../helpers/queued_toasts.dart';
import '../../helpers/run_async_until.dart';
import '../../helpers/settled_decisions.dart';
import '../../helpers/stub_track_sync.dart';
import '../../helpers/test_container.dart';
import '../../helpers/test_offline.dart';
import '../../helpers/test_zones.dart';

export 'package:frontend/features/duplicates/duplicates_viewmodel.dart';
export 'package:frontend/models/app/load_status.dart';
export 'package:frontend/models/duplicate_pair_status.dart';
export 'package:frontend/models/server_blocked_reason.dart';

export '../../helpers/fake_duplicates_server.dart';

/// The page over a [server] whose answers the test steers. The deletions are
/// [deletions], or those of [manager]. The preview, the library on this device
/// and what the server says of itself are faked too.
class DuplicatesHarness {
  DuplicatesHarness({
    FakeDuplicatesServer? server,
    bool isOffline = false,
    this.manager,
  }) : server = server ?? FakeDuplicatesServer(fivePairs()),
       _offline = TestOffline(isOffline);

  /// Opens the page and waits for its first pair and its summary.
  static Future<DuplicatesHarness> opened({
    FakeDuplicatesServer? server,
    DeleteJobsManager? manager,
  }) async {
    final h = DuplicatesHarness(server: server, manager: manager);
    await h.open();
    await h.shows(
      (state) =>
          state.status is ReadyStatus && state.summaryStatus is ReadyStatus,
    );
    return h;
  }

  final FakeDuplicatesServer server;
  final DeleteJobsManager? manager;
  final TestOffline _offline;
  final sync = RecordingTrackSync();
  final deletions = FakeDeleteJobsManager();
  final RecordedPreview player = _LatePreview();
  final _blocked = testValue(ServerBlockedReason.none);
  final _allowsDelete = testValue(true);
  final _library = testValue(const <String, TrackUI>{});

  late final container = testContainer(
    overrides: [
      libraryToolsApiProvider.overrideWithValue(server),
      offlineModeProvider.overrideWith(() => _offline),
      trackSyncProvider.overrideWith(() => sync),
      deleteJobsManagerProvider.overrideWithValue(manager ?? deletions),
      serverBlockedProvider.overrideWith((ref) => ref.watch(_blocked)),
      zoneOffsetProvider.overrideWithValue(pacificZone),
      previewPlayerProvider.overrideWith(() => player),
      streamsUnavailableNowProvider.overrideWith(
        (ref) => ref.watch(offlineModeProvider),
      ),
      libraryTrackProvider.overrideWith(
        (ref, uuid) => Stream.value(ref.watch(_library)[uuid]),
      ),
      libraryToolsFeatureProvider.overrideWith(
        (ref) async => AdvertisedFeature(
          LibraryToolsFeature(
            version: 1,
            serverDelete: ref.watch(_allowsDelete),
            duplicateReview: true,
          ),
          fromCache: false,
        ),
      ),
    ],
  );

  ProviderSubscription<DuplicatesState>? _page;
  ProviderSubscription<CopyActionsState>? _copies;

  Future<void> open() async {
    container
      ..listen(offlineModeProvider, (_, _) {})
      ..listen(trackSyncProvider, (_, _) {});
    await container.read(trackSyncProvider.future);
    container.read(navigationCommandsProvider).open(const OpenDuplicates());
    draw();
  }

  /// The states the page was in while it was drawn, oldest first.
  final states = <DuplicatesState>[];

  void draw() {
    _page = container.listen(
      duplicatesStateProvider,
      (_, state) => states.add(state),
      fireImmediately: true,
    );
    drawCopies();
  }

  void _hide() {
    _page!.close();
    hideCopies();
  }

  /// Draws the page without the copies of its pair, until [drawCopies].
  void hideCopies() => _copies!.close();

  void drawCopies() =>
      _copies = container.listen(copyActionsStateProvider, (_, _) {});

  void coverWith(Destination page) {
    container.read(navigationCommandsProvider).open(page);
    _hide();
  }

  /// Closes the page in front, and draws this one if it is then in front.
  void goBack() {
    final navigation = container.read(navigationProvider);
    container
        .read(navigationCommandsProvider)
        .close(navigation.openPagesOf(navigation.tab).last);
    if (container.read(navigationProvider).isOpen(const OpenDuplicates())) {
      draw();
    } else {
      _hide();
    }
  }

  DuplicatesState get state => container.read(duplicatesStateProvider);

  DuplicatesCommands get commands => container.read(duplicatesCommandsProvider);

  CopyActionsState get copies => container.read(copyActionsStateProvider);

  CopyActionsCommands get copyCommands =>
      container.read(copyActionsCommandsProvider);

  /// The first state from now on that [matches].
  Future<DuplicatesState> shows(bool Function(DuplicatesState state) matches) =>
      _first(
        duplicatesStateProvider,
        matches,
        describe: () => '${state.summed}, ${state.status}',
      );

  /// As [shows], of what can be done with the copies on screen.
  Future<CopyActionsState> offers(
    bool Function(CopyActionsState copies) matches,
  ) => _first(
    copyActionsStateProvider,
    matches,
    describe: () =>
        '${copies.copies}, offers delete: ${copies.offersDelete}, '
        'can delete: ${copies.canDelete}, ${copies.deleteStatus}',
  );

  Future<S> _first<S>(
    ProviderListenable<S> provider,
    bool Function(S state) matches, {
    required String Function() describe,
  }) =>
      waitForEmission<S>(
        subscribe: (onValue) => container
            .listen(
              provider,
              (_, state) => onValue(state),
              fireImmediately: true,
            )
            .close,
        matches: matches,
      ).timeout(
        const Duration(seconds: 10),
        onTimeout: () => fail('It stayed at ${describe()}'),
      );

  List<Destination> get destinations => queuedDestinations(container);

  /// Waits for the state that [summed] describes.
  Future<void> showsSummed(String summed) =>
      shows((state) => state.summed == summed);

  /// Lets the oldest answer to [call] out, and waits until the page has heard
  /// of it.
  Future<void> release(DuplicatesCall call) async {
    await server.release(call);
    await container.pump();
  }

  /// Waits until no decision is being sent and the page has heard of it.
  Future<void> decided() async {
    await decisionsSettled(container);
    await container.pump();
  }

  /// Presses Next until the pair [letter] is on screen.
  Future<void> goTo(String letter) async {
    while (state.letter != letter) {
      final before = state.letter;
      commands.pressNext();
      await shows((state) => state.letter != before && state.pair != null);
    }
  }

  void setAside() => commands.pressSetAside(state.pair!.id);

  void restore() => commands.pressRestore(state.pair!.id);

  List<String> get toasts => [
    for (final toast in queuedToasts(container)) toast.message,
  ];

  /// Presses Undo on the toast that came last.
  void pressUndo() => queuedToasts(
    container,
  ).lastWhere((toast) => toast.action != null).action!.onPressed();

  void goOffline() => _offline.set(true);

  void goOnline() => _offline.set(false);

  set blocked(ServerBlockedReason reason) =>
      container.read(_blocked.notifier).set(reason);

  set serverAllowsDelete(bool value) =>
      container.read(_allowsDelete.notifier).set(value);

  /// The tracks that the library on this device has.
  set library(List<TrackUI> tracks) => container.read(_library.notifier).set({
    for (final track in tracks) track.uuidId: track,
  });

  /// A library sync begins and ends with [line], after which [deleted] are gone
  /// from this device.
  void runSync({
    SyncLine line = const NoSyncLine(),
    Set<String> deleted = const {},
  }) => sync
    ..set(const TrackSyncState(isSyncing: true, library: SyncingLine()))
    ..set(TrackSyncState(library: line, deletedTrackUuids: deleted));

  List<String> get lists => server.callsOf('listDuplicates');

  int get summaries => server.callsOf('duplicateSummary').length;
}

/// The track [uuid] as the library on this device has it.
TrackUI libraryTrack(String uuid, {int revision = 1, int? size}) => TrackUI(
  uuidId: uuid,
  createdAt: 0,
  lastUpdated: 0,
  revision: revision,
  duration: null,
  bitrateKbps: null,
  sampleRateHz: null,
  channels: null,
  hasAlbumArt: false,
  masterSizeBytes: size,
);

extension ShownPair on DuplicatesState {
  /// The first letter of the pair's ids; null without a pair.
  String? get letter => pair?.id[0];

  /// 'f 2 of 5, 0 dismissed': the pair and the counts, '?' for what is not
  /// known.
  String get summed =>
      '${letter ?? '-'} ${position ?? '-'} of ${count ?? '?'}, '
      '${switch (filter) {
        DuplicatePairStatus.open => '${dismissedCount ?? '?'} dismissed',
        DuplicatePairStatus.dismissed => '${openCount ?? '?'} open',
      }}';

  /// Why the last read failed; null when it did not.
  String? get moreError => switch (moreStatus) {
    ErrorStatus(:final message) => message,
    _ => null,
  };
}

/// A preview whose state follows a close a moment later, as the real one's
/// does: this page's preview is closed while its provider is disposed, when no
/// state may change.
class _LatePreview extends RecordedPreview {
  @override
  Future<void> close() async {
    await Future<void>.microtask(() {});
    await super.close();
  }
}
