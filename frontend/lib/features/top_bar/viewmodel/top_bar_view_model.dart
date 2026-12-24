import 'dart:async';

import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/playable_list.dart';
import 'package:frontend/models/shuffle_library_label.dart';
import 'package:frontend/playback/media_token_binding.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/library_action_runner.dart';
import 'package:frontend/services/library_actions.dart';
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
      trackCount: ref.watch(_trackCountProvider).value,
      canPlay: ref.watch(_canPlayProvider).value,
    );
    return _currentState();
  }

  TopBarState _currentState() {
    final (:isOffline, :isSynced, :trackCount, :canPlay) = _reading;
    return TopBarState(
      isOffline: isOffline,
      trackCount: isSynced && !isOffline ? trackCount : null,
      shuffle: trackCount == null || trackCount == 0
          ? null
          : LibraryShuffle(
              label: shuffleLibraryLabel(isOffline: isOffline),
              offReason: isOffline && canPlay == false
                  ? nothingPlaysOfflineMessage
                  : null,
              isBusy: _runner.busy,
            ),
    );
  }

  @override
  void pressShuffle() {
    final shuffle = state.shuffle;
    if (shuffle == null || shuffle.offReason != null) return;
    unawaited(_runner.run((actions) => actions.shuffleList(_library)));
  }
}

typedef _Reading = ({
  bool isOffline,
  bool isSynced,

  /// Of the library on this device. Null until it has been read.
  int? trackCount,

  /// Null until that is known.
  bool? canPlay,
});

final _everyTrack = ListQuery(kind: MediaKind.tracks);
final _library = QueryList(_everyTrack);

final _trackCountProvider = StreamProvider.autoDispose<int>(
  (ref) => ref.watch(browseRepositoryProvider).watchCount(_everyTrack),
);

final _canPlayProvider = StreamProvider.autoDispose<bool>(
  (ref) => ref.watch(libraryActionsProvider).watchCanPlay(_library),
);

final topBarStateProvider = NotifierProvider<TopBarViewModel, TopBarState>(
  TopBarViewModel.new,
);

final topBarCommandsProvider = Provider<TopBarCommands>(
  (ref) => ref.watch(topBarStateProvider.notifier),
);
