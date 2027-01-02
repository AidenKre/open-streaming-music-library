import 'package:flutter/foundation.dart';
import 'package:frontend/services/history/history_diagnostics.dart';

/// What the history sync state means for a statistics snapshot (the sync
/// freshness and pending-upload indicator). A model rule: the view only
/// renders it.
@immutable
final class ListeningSyncNote {
  const ListeningSyncNote({
    required this.syncFailed,
    this.refusal,
    required this.pendingListens,
  });

  /// From [diagnostics] (null while unknown) and the count of the listens in
  /// the snapshot's period still waiting to upload.
  factory ListeningSyncNote.of({
    required HistoryDiagnostics? diagnostics,
    required int pendingListens,
  }) {
    final syncFailed =
        diagnostics != null &&
        !diagnostics.waitingForServerSupport &&
        (diagnostics.lastError != null || diagnostics.quarantined > 0);
    return ListeningSyncNote(
      syncFailed: syncFailed,
      refusal: syncFailed ? diagnostics.syncRefusal : null,
      pendingListens: pendingListens,
    );
  }

  /// Sync is failing: other devices' listens (or some of this device's) may be
  /// missing. Never for a server that does not sync history.
  final bool syncFailed;

  /// The server's own sentence when the failed sync is a final refusal.
  final String? refusal;

  /// Counted listens in the snapshot's period not uploaded yet.
  final int pendingListens;
}
