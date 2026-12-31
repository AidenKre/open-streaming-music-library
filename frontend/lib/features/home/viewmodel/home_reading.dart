import 'package:frontend/models/app/library_tool.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/library_shuffle.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/library_shuffle.dart';
import 'package:frontend/services/library_sync_status.dart';
import 'package:frontend/services/library_tools.dart';
import 'package:riverpod/riverpod.dart';

/// What the app knows now of what Home shows beside its sections.
typedef HomeReading = ({
  /// How many tracks, albums and downloaded tracks the library on this device
  /// has.
  AsyncValue<int> tracks,
  AsyncValue<int> albums,
  AsyncValue<int> downloads,

  /// Whether a whole library sync has ended on this device. Null while that is
  /// not known.
  bool? hasSynced,
  bool isOffline,
  LibraryShuffle? shuffle,
  List<HomeShortcut> shortcuts,
  SyncLine syncLine,
});

final _albumCountProvider = listCountProvider(
  ListQuery(kind: MediaKind.albums),
);

/// Reads again the numbers of [HomeReading] that could not be read. A sync that
/// changes nothing brings no new ones.
void readFailedCountsAgain(Ref ref) {
  for (final count in [
    libraryTrackCountProvider,
    _albumCountProvider,
    downloadedTrackCountProvider,
  ]) {
    if (ref.read(count).hasError) ref.invalidate(count);
  }
}

final homeReadingProvider = Provider.autoDispose<HomeReading>(
  (ref) => (
    tracks: ref.watch(libraryTrackCountProvider),
    albums: ref.watch(_albumCountProvider),
    downloads: ref.watch(downloadedTrackCountProvider),
    hasSynced: ref.watch(libraryCatalogSyncedProvider).value,
    isOffline: ref.watch(offlineModeProvider),
    shuffle: ref.watch(libraryShuffleProvider),
    shortcuts: ref.watch(homeShortcutsProvider),
    syncLine: ref.watch(syncLineProvider),
  ),
);
