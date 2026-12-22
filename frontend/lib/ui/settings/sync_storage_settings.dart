import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/ui/settings/connection_settings.dart';
import 'package:frontend/ui/settings/credential_storage_diagnostics_view.dart';
import 'package:frontend/ui/settings/history_diagnostics_view.dart';
import 'package:frontend/ui/settings/settings_section.dart';
import 'package:frontend/ui/settings/storage_cleanup_diagnostics_view.dart';
import 'package:frontend/ui/settings/upload_diagnostics_view.dart';

/// One feature's contribution to "Sync & storage": a summary row in
/// Settings and a detail block on the diagnostics page
/// (`SessionDestination.syncDiagnostics`). Adding one is an entry in
/// [diagnosticsRowsProvider].
@immutable
class DiagnosticsRow {
  const DiagnosticsRow({
    required this.id,
    required this.buildSummary,
    required this.buildDetail,
  });

  final String id;
  final WidgetBuilder buildSummary;
  final WidgetBuilder buildDetail;
}

/// The contributed diagnostics rows, in display order.
final diagnosticsRowsProvider = Provider<List<DiagnosticsRow>>(
  (ref) => const [
    historyDiagnosticsRow,
    credentialStorageDiagnosticsRow,
    uploadDiagnosticsRow,
    storageCleanupDiagnosticsRow,
  ],
);

/// The summary of each diagnostics row, offered only inside a live session.
SettingsSection syncStorageSettings(List<DiagnosticsRow> diagnostics) =>
    SettingsSection(
      id: 'sync_storage',
      title: 'Sync & storage',
      rows: [
        for (final row in diagnostics)
          SettingsRow(
            isAvailable: sessionIsLiveProvider,
            build: row.buildSummary,
          ),
      ],
    );
