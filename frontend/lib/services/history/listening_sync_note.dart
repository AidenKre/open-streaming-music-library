import 'package:flutter/foundation.dart';
import 'package:frontend/services/history/history_diagnostics.dart';

/// What the history sync state means for a statistics snapshot (the sync
/// freshness and pending-upload indicator). A model rule: the view only
/// renders it.
@immutable
final class ListeningSyncNote {
  const ListeningSyncNote({
    required this.serverWithoutSync,
    required this.syncProblem,
    required this.syncFailed,
    this.refusal,
    required this.pendingListens,
    required this.allUploaded,
  });

  /// From [diagnostics] (null while unknown) and the count of the listens in
  /// the snapshot's period still waiting to upload.
  factory ListeningSyncNote.of({
    required HistoryDiagnostics? diagnostics,
    required int pendingListens,
  }) {
    final serverWithoutSync = diagnostics?.waitingForServerSupport ?? false;
    final syncFailed =
        diagnostics != null &&
        !serverWithoutSync &&
        (diagnostics.lastError != null || diagnostics.quarantined > 0);
    final syncProblem =
        syncFailed ||
        diagnostics != null &&
            !serverWithoutSync &&
            (diagnostics.frozenListens > 0 || diagnostics.listenError != null);
    return ListeningSyncNote(
      serverWithoutSync: serverWithoutSync,
      syncProblem: syncProblem,
      syncFailed: syncFailed,
      refusal: syncProblem ? diagnostics.syncRefusal : null,
      pendingListens: pendingListens,
      allUploaded:
          diagnostics != null &&
          !serverWithoutSync &&
          !syncProblem &&
          diagnostics.pendingListens == 0 &&
          pendingListens == 0,
    );
  }

  /// The server does not sync history: only this device's listens count.
  final bool serverWithoutSync;

  /// Sync or listen recording is failing: other devices' listens (or some
  /// of this device's) may be missing.
  final bool syncProblem;

  /// Sync itself is failing, not only the saving of a listen.
  final bool syncFailed;

  /// The server's own sentence when the sync problem is a final refusal.
  final String? refusal;

  /// Counted listens in the snapshot's period not uploaded yet.
  final int pendingListens;

  /// Known that no listen of this device waits, whatever its date, and that
  /// nothing fails.
  final bool allUploaded;
}
