import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/condition_texts.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/history/history_providers.dart';
import 'package:frontend/services/last_syncs.dart';
import 'package:frontend/services/live_value.dart';
import 'package:riverpod/riverpod.dart';

/// What every page says about the sync: nothing offline, where the offline
/// banner explains and no sync can run. Listens that the server lost are said
/// only while there is nothing to say about the library.
final syncLineProvider = Provider<SyncLine>((ref) {
  if (ref.watch(offlineModeProvider)) return const NoSyncLine();
  final library =
      ref.watch(trackSyncProvider.select((sync) => sync.value?.library)) ??
      const NoSyncLine();
  if (library is! NoSyncLine) return library;
  final history = liveValue(ref, ref.watch(historySyncStatusProvider));
  return history.serverRegressed ? const ListensRestoredLine() : library;
});

/// Whether a complete library (catalog) sync has ever ended well on this
/// device: [lastSyncsProvider] keeps that time through a log-out and a restored
/// server, and a reset clears it. Only then does an empty device library mean
/// an empty library.
final libraryCatalogSyncedProvider = FutureProvider<bool>((ref) async {
  final syncs = await ref.watch(lastSyncsProvider.future);
  return syncs.endedAt.containsKey(SyncJob.library);
});

/// What stands in place of a list while this device has no tracks. [hasSynced]
/// is what [libraryCatalogSyncedProvider] gives, null while that is not known;
/// [actions] are those of a library that is known to be empty,
/// [notSyncedActions] those of one that has not synced and is not syncing.
LoadStatus statusOfEmptyLibrary({
  required bool? hasSynced,
  required SyncLine syncLine,
  List<PageAction> actions = const [],
  List<PageAction> notSyncedActions = const [],
}) => switch (hasSynced) {
  true => EmptyStatus(actions: actions),
  false when syncLine is! SyncingLine => EmptyStatus(
    message: libraryNotSyncedMessage,
    actions: notSyncedActions,
  ),
  _ => const LoadingStatus(),
};

/// What stands in place of a library that cannot be shown, which [message]
/// tells of. With downloads on this device, [downloadedCount] so many, they can
/// still be shuffled and, when the page [offersFilter] to narrow its lists to
/// them, be shown.
LoadStatus statusOfFailedLibrary({
  required int? downloadedCount,
  required bool offersFilter,
  String message = libraryLoadFailedMessage,
  bool canRetry = true,
}) {
  final hasDownloads = (downloadedCount ?? 0) > 0;
  return ErrorStatus(
    message: message,
    canRetry: canRetry,
    actions: [
      if (hasDownloads && offersFilter) PageAction.playOffline,
      if (hasDownloads) PageAction.shuffleDownloaded,
    ],
  );
}

/// What stands in place of a list that was read and has no row. [hasMusic] is
/// what `libraryHasMusicProvider` gives, [message] says what is missing in a
/// library that has music. It is said at once of a list whose rows the filter
/// hides ([isHiddenByFilter]), else only after a whole sync, as until then the
/// row may still come; the rest is as for [statusOfEmptyLibrary].
LoadStatus statusOfEmptyList({
  required String message,
  required bool? hasMusic,
  required bool? hasSynced,
  required SyncLine syncLine,
  bool isHiddenByFilter = false,
  List<PageAction> emptyLibraryActions = const [],
}) {
  if (isHiddenByFilter) {
    return EmptyStatus(
      message: message,
      actions: const [PageAction.browseServer],
    );
  }
  return switch (hasMusic) {
    null => const LoadingStatus(),
    true when hasSynced ?? false => EmptyStatus(message: message),
    _ => statusOfEmptyLibrary(
      hasSynced: hasSynced,
      syncLine: syncLine,
      actions: emptyLibraryActions,
    ),
  };
}
