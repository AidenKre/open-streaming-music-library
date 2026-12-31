import 'dart:async';

import 'package:frontend/models/library_shuffle.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/playable_list.dart';
import 'package:frontend/models/shuffle_library_label.dart';
import 'package:frontend/playback/media_token_binding.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/library_action_runner.dart';
import 'package:frontend/services/library_actions.dart';
import 'package:riverpod/riverpod.dart';

final _everyTrack = ListQuery(kind: MediaKind.tracks);
final _everyDownload = ListQuery(
  kind: MediaKind.tracks,
  filter: LibraryFilter.downloaded,
);

/// Every track of the library on this device.
final wholeLibrary = QueryList(_everyTrack);

/// How many tracks the library on this device has.
final libraryTrackCountProvider = listCountProvider(_everyTrack);

/// Whether the library on this device has a track; true when that cannot be
/// read. Null while it is not known.
final libraryHasMusicProvider = Provider.autoDispose<bool?>(
  (ref) => switch (ref.watch(libraryTrackCountProvider)) {
    AsyncValue(value: final count?) => count > 0,
    AsyncValue(hasError: true) => true,
    _ => null,
  },
);

/// Every downloaded track of the library.
final downloadedLibrary = QueryList(_everyDownload);

/// How many tracks of the library are downloaded.
final downloadedTrackCountProvider = listCountProvider(_everyDownload);

/// The button that shuffles [wholeLibrary], never busy. Null while the library
/// has no tracks, or has not been read.
final libraryShuffleProvider = Provider.autoDispose<LibraryShuffle?>((ref) {
  final onlyDownloadsPlay = ref.watch(streamsUnavailableNowProvider);
  final canPlay = ref.watch(canPlayListProvider(wholeLibrary));
  final trackCount = ref.watch(libraryTrackCountProvider).value;
  if (trackCount == null || trackCount == 0) return null;
  return LibraryShuffle(
    label: shuffleLibraryLabel(isOffline: onlyDownloadsPlay),
    offReason: playOffReasonOfList(
      isOffline: ref.watch(offlineModeProvider),
      onlyDownloadsPlay: onlyDownloadsPlay,
      canPlay: canPlay,
    ),
  );
});

/// Starts [wholeLibrary] for a view model's [LibraryShuffle] button.
class LibraryShuffleStart {
  LibraryShuffleStart(this._runner);

  final LibraryActionRunner _runner;
  bool _isAsked = false;

  /// Whether the queue of the shuffled library is being made, and not that of
  /// another action of the runner.
  bool get isBusy => _isAsked && _runner.busy;

  /// Does nothing while [shuffle] is absent or off, or the runner is busy.
  void press(LibraryShuffle? shuffle) {
    if (shuffle == null || shuffle.offReason != null || _runner.busy) return;
    _isAsked = true;
    unawaited(
      _runner
          .run((actions) => actions.shuffleList(wholeLibrary))
          .whenComplete(() => _isAsked = false),
    );
  }
}
