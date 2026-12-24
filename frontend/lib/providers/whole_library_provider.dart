import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/library_sync_status.dart';
import 'package:riverpod/riverpod.dart';

/// Whether this device is known to hold the whole library, so that no tracks
/// here means an empty library: a complete sync has finished, and none runs or
/// has failed since. Null while it is not known whether one ever finished.
///
/// It is not read from [librarySyncStatusProvider], which hides a failed sync
/// while offline.
final hasWholeLibraryProvider = Provider<bool?>((ref) {
  final isSettled = ref.watch(
    trackSyncProvider.select(
      (sync) => switch (sync.value) {
        null => true,
        final last => !last.librarySyncing && last.libraryError == null,
      },
    ),
  );
  return switch (ref.watch(libraryCatalogSyncedProvider).value) {
    null => null,
    final hasSynced => hasSynced && isSettled,
  };
});
