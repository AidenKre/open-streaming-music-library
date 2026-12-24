import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:riverpod/riverpod.dart';

/// What every page says about the library sync: nothing offline, where the
/// offline banner explains and no sync can run.
final syncLineProvider = Provider<SyncLine>((ref) {
  if (ref.watch(offlineModeProvider)) return const NoSyncLine();
  return ref.watch(trackSyncProvider.select((sync) => sync.value?.library)) ??
      const NoSyncLine();
});

/// Whether a complete library (catalog) sync has finished since this device
/// was bound to this server and user: the stored marker
/// `server_binding.catalog_reconciled_at_binding` (kept across a log-out,
/// with the device library; cleared by a reset or a restored server).
/// Only then does an empty device library mean an empty library. Read again
/// whenever a library sync starts or ends; false with no binding.
final libraryCatalogSyncedProvider = FutureProvider<bool>((ref) async {
  ref.watch(trackSyncProvider.select((a) => a.value?.library is SyncingLine));
  final binding = await ref.read(serverBindingRepositoryProvider).current();
  return binding?.catalogReconciled ?? false;
});
