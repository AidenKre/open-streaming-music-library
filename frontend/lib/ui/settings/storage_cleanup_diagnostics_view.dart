import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/services/storage/owned_file_cleanup_providers.dart';
import 'package:frontend/ui/navigation/ask_for_destination.dart';
import 'package:frontend/ui/settings/sync_storage_settings.dart';

/// Owned-file cleanup's "Sync & storage" contribution.
const storageCleanupDiagnosticsRow = DiagnosticsRow(
  id: 'storage_cleanup',
  buildSummary: _summary,
);

Widget _summary(BuildContext context) => const _StorageCleanupRow();

class _StorageCleanupRow extends ConsumerWidget {
  const _StorageCleanupRow();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Still loading is unknown, not zero: no subtitle.
    final pending = ref.watch(ownedFileCleanupPendingCountProvider).value;
    return ListTile(
      leading: const Icon(Icons.cleaning_services_outlined),
      title: const Text('Storage cleanup'),
      subtitle: pending == null ? null : Text(storageCleanupText(pending)),
      onTap: () => askForDestination(context, const OpenSyncDiagnostics()),
    );
  }
}
