import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/services/uploads/upload_diagnostics.dart';
import 'package:frontend/ui/navigation/ask_for_destination.dart';
import 'package:frontend/ui/settings/sync_storage_settings.dart';

/// Uploads' "Sync & storage" contribution.
const uploadDiagnosticsRow = DiagnosticsRow(
  id: 'uploads',
  buildSummary: _summary,
);

Widget _summary(BuildContext context) => const _UploadsRow();

class _UploadsRow extends ConsumerWidget {
  const _UploadsRow();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final d = ref.watch(uploadDiagnosticsProvider).value;
    return ListTile(
      leading: const Icon(Icons.upload_outlined),
      title: const Text('Uploads'),
      subtitle: d == null ? null : Text(d.summary),
      onTap: () => askForDestination(context, const OpenSyncDiagnostics()),
    );
  }
}
