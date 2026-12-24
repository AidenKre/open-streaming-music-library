import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/top_bar/top_bar_viewmodel.dart';
import 'package:frontend/playback/media_token_binding.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/services/library_sync_status.dart';
import 'package:frontend/services/track_sync.dart';
import 'package:riverpod/misc.dart' show Override;

import '../../helpers/activity_fakes.dart';
import '../../helpers/library_harness.dart';
import '../../helpers/server_binding.dart';
import '../../repositories/catalog_seed.dart';

/// The top bar over a library of the tracks it is made with.
class TopBarHarness extends LibraryHarness {
  TopBarHarness._({
    required super.offline,
    required bool isSynced,
    required List<String> tracks,
  }) : _isSynced = isSynced,
       _tracks = tracks;

  /// [isSynced] is whether a complete sync was made before.
  static Future<TopBarHarness> create({
    bool offline = false,
    bool isSynced = true,
    List<String> tracks = const ['c', 'a', 'b'],
    bool? canPlay = true,
  }) async {
    final harness = TopBarHarness._(
      offline: offline,
      isSynced: isSynced,
      tracks: tracks,
    );
    harness.actions.canPlay = canPlay;
    await harness.start();
    harness.container
      ..listen(libraryCatalogSyncedProvider, (_, _) {})
      ..listen(
        topBarStateProvider,
        (_, state) => harness._states.add(state),
        fireImmediately: true,
      );
    return harness;
  }

  final bool _isSynced;
  final List<String> _tracks;
  final _states = <TopBarState>[];
  final _isServerBlocked = testValue(false);

  @override
  List<Override> get overrides => [
    streamsUnavailableNowProvider.overrideWith(
      (ref) => ref.watch(offlineModeProvider) || ref.watch(_isServerBlocked),
    ),
  ];

  @override
  Future<void> seed(CatalogSeed seed) async {
    await seed.artist(4, 'Ann');
    await seed.album(9, artistId: 4, name: 'Air');
    for (final uuid in _tracks) {
      await _add(seed, uuid);
    }
    if (_isSynced) await seedTestBinding(db, reconciled: true);
  }

  Future<void> _add(CatalogSeed seed, String uuid) =>
      seed.track(uuid, artistId: 4, albumId: 9);

  /// A sync brings the track [uuid].
  Future<void> addTrack(String uuid) => _add(CatalogSeed(db), uuid);

  /// A sync of the library runs from its start to its end.
  Future<void> syncLibrary() async {
    sync.set(const TrackSyncState(isSyncing: true, librarySyncing: true));
    await container.read(libraryCatalogSyncedProvider.future);
    await container.pump();
    await seedTestBinding(db, reconciled: true);
    sync.set(const TrackSyncState());
    await container.read(libraryCatalogSyncedProvider.future);
    await container.pump();
  }

  /// The server gives this device nothing, or something again, while the app
  /// is online.
  set isServerBlocked(bool value) =>
      container.read(_isServerBlocked.notifier).set(value);

  TopBarCommands get commands => container.read(topBarCommandsProvider);

  /// The numbers of tracks that were shown one after the other.
  List<int?> get shownCounts {
    final counts = <int?>[];
    for (final TopBarState(:trackCount) in _states) {
      if (counts.isEmpty || counts.last != trackCount) counts.add(trackCount);
    }
    return counts;
  }

  /// Waits until the top bar is in a state that [matches].
  Future<TopBarState> shows(bool Function(TopBarState state) matches) =>
      firstState(topBarStateProvider, matches, describe: _describe);

  /// Waits until the top bar is in [state].
  Future<void> showsAll(TopBarState state) => shows((shown) => shown == state);

  /// Presses Shuffle library, and waits until what that started has ended.
  Future<void> shuffle() async {
    final before = actions.calls.length;
    commands.pressShuffle();
    await shows((state) => state.shuffle?.isBusy == false);
    expect(actions.calls, hasLength(before + 1));
  }
}

String _describe(TopBarState? state) => switch (state) {
  null => 'nothing',
  TopBarState(:final isOffline, :final trackCount, :final shuffle) =>
    'offline: $isOffline, tracks: $trackCount, button: ${shuffle?.label}, '
        'off: ${shuffle?.offReason}, busy: ${shuffle?.isBusy}',
};
