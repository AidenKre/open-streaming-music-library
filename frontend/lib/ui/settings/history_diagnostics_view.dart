import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/services/history/history_diagnostics.dart';
import 'package:frontend/ui/navigation/ask_for_destination.dart';
import 'package:frontend/ui/settings/sync_storage_settings.dart';

/// History sync's "Sync & storage" contribution.
const historyDiagnosticsRow = DiagnosticsRow(
  id: 'history',
  buildSummary: _summary,
);

Widget _summary(BuildContext context) => const _HistorySyncRow();

class _HistorySyncRow extends ConsumerWidget {
  const _HistorySyncRow();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final diagnostics = ref.watch(historyDiagnosticsProvider).value;
    final isOffline = ref.watch(offlineModeProvider);
    return ListTile(
      leading: const Icon(Icons.history),
      title: const Text('History sync'),
      subtitle: diagnostics == null
          ? null
          : Text(diagnostics.summary(isOffline: isOffline)),
      onTap: () => askForDestination(context, const OpenSyncDiagnostics()),
    );
  }
}
