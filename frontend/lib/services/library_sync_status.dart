import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:riverpod/riverpod.dart';

/// The library (catalog) sync as the user should see it (the session host's
/// sync has bounded loading/error/retry feedback).
enum LibrarySyncStatus {
  /// Nothing to show: no result yet, the last sync succeeded, or offline
  /// (the offline banner explains, and a sync can't run).
  idle,

  /// A sync is running.
  syncing,

  /// The last sync failed while online; [librarySyncRefusalProvider] has the
  /// server's own sentence, if it sent one with a refusal.
  failed,

  /// The last sync failed because the server's library looks restored from
  /// an older backup: retrying cannot help, only a reset of this device.
  serverRestored,
}

/// The state of the library sync; [syncLineProvider] has what a page says
/// about it.
final librarySyncStatusProvider = Provider<LibrarySyncStatus>((ref) {
  if (ref.watch(offlineModeProvider)) return LibrarySyncStatus.idle;
  final state = ref.watch(trackSyncProvider).value;
  if (state == null) return LibrarySyncStatus.idle;
  // Library (catalog) syncs only: a conflict's single-track refresh neither
  // shows progress nor sets or clears the library's error.
  if (state.librarySyncing) return LibrarySyncStatus.syncing;
  if (state.libraryServerRestored) return LibrarySyncStatus.serverRestored;
  if (state.libraryError != null) return LibrarySyncStatus.failed;
  return LibrarySyncStatus.idle;
});

/// The server's own sentence for the last library sync's refusal, when the
/// server said a retry cannot help (`retryable: false`); null while offline,
/// while a sync runs, and whenever the status is not
/// [LibrarySyncStatus.failed]. The status itself stays `failed`.
final librarySyncRefusalProvider = Provider<String?>((ref) {
  if (ref.watch(librarySyncStatusProvider) != LibrarySyncStatus.failed) {
    return null;
  }
  return ref.watch(trackSyncProvider).value?.libraryRefusal;
});

/// What every page says about the library sync, sentence included.
final syncLineProvider = Provider<SyncLine>((ref) {
  switch (ref.watch(librarySyncStatusProvider)) {
    case LibrarySyncStatus.idle:
      return const NoSyncLine();
    case LibrarySyncStatus.syncing:
      return const SyncingLine();
    case LibrarySyncStatus.failed:
      final refusal = ref.watch(librarySyncRefusalProvider);
      return refusal == null
          ? const SyncFailedLine()
          : SyncRefusedLine(refusal);
    case LibrarySyncStatus.serverRestored:
      return const ServerRestoredLine();
  }
});

/// Whether a complete library (catalog) sync has finished since this device
/// was bound to this server and user: the stored marker
/// `server_binding.catalog_reconciled_at_binding` (kept across a log-out,
/// with the device library; cleared by a reset or a restored server).
/// Only then does an empty device library mean an empty library. Read again
/// whenever a library sync starts or ends; false with no binding.
final libraryCatalogSyncedProvider = FutureProvider<bool>((ref) async {
  ref.watch(trackSyncProvider.select((a) => a.value?.librarySyncing));
  final binding = await ref.read(serverBindingRepositoryProvider).current();
  return binding?.catalogReconciled ?? false;
});
