import 'dart:async';

import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/models/library_shuffle.dart';
import 'package:frontend/playback/media_token_binding.dart';
import 'package:frontend/services/library_action_runner.dart';
import 'package:frontend/services/library_shuffle.dart';
import 'package:frontend/services/library_sync_status.dart';
import 'package:riverpod/riverpod.dart';

import 'top_bar_commands.dart';
import 'top_bar_state.dart';

/// The connection text and the Shuffle library button of the wide top bar. It
/// is one for all pages and lives as long as the session.
class TopBarViewModel extends ViewModel<TopBarState> implements TopBarCommands {
  late final _runner = LibraryActionRunner(
    () => ref,
    onBusy: (_) => state = _currentState(),
  );
  late _Reading _reading;

  @override
  TopBarState build() {
    _reading = (
      isOffline: ref.watch(streamsUnavailableNowProvider),
      isSynced: ref.watch(libraryCatalogSyncedProvider).value ?? false,
      trackCount: ref.watch(libraryTrackCountProvider).value,
      shuffle: ref.watch(libraryShuffleProvider),
    );
    return _currentState();
  }

  TopBarState _currentState() {
    final (:isOffline, :isSynced, :trackCount, :shuffle) = _reading;
    return TopBarState(
      isOffline: isOffline,
      trackCount: isSynced && !isOffline ? trackCount : null,
      shuffle: shuffle?.withBusy(_runner.busy),
    );
  }

  @override
  void pressShuffle() {
    final shuffle = state.shuffle;
    if (shuffle == null || shuffle.offReason != null) return;
    unawaited(_runner.run((actions) => actions.shuffleList(wholeLibrary)));
  }
}

typedef _Reading = ({
  bool isOffline,
  bool isSynced,

  /// Of the library on this device. Null until it has been read.
  int? trackCount,

  LibraryShuffle? shuffle,
});

final topBarStateProvider = NotifierProvider<TopBarViewModel, TopBarState>(
  TopBarViewModel.new,
);

final topBarCommandsProvider = Provider<TopBarCommands>(
  (ref) => ref.watch(topBarStateProvider.notifier),
);
