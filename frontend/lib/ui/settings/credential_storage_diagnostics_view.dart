import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/credential_storage_status.dart';
import 'package:frontend/providers/credential_storage_status_provider.dart';
import 'package:frontend/ui/navigation/ask_for_destination.dart';
import 'package:frontend/ui/settings/sync_storage_settings.dart';

/// Where the sign-in is stored: secure storage, or
/// the owner-only fallback file and why. A view only: it observes the store's
/// status.
const credentialStorageDiagnosticsRow = DiagnosticsRow(
  id: 'sign_in_storage',
  buildSummary: _summary,
);

Widget _summary(BuildContext context) => const _StorageLine();

class _StorageLine extends ConsumerWidget {
  const _StorageLine();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status = ref.watch(credentialStorageStatusProvider);
    return ValueListenableBuilder<CredentialStorageStatus>(
      valueListenable: status,
      builder: (context, value, _) => ListTile(
        leading: const Icon(Icons.lock_outline),
        title: const Text('Sign-in storage'),
        subtitle: Text(value.diagnosticsLine),
        onTap: () => askForDestination(context, const OpenSyncDiagnostics()),
      ),
    );
  }
}
