import 'dart:developer' as developer;

import 'package:frontend/services/download/download_reconciliation_service.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:riverpod/riverpod.dart';

/// Tells the catalog what playback found out about a downloaded file. Nothing
/// here fails: playback goes on without it, and the next resume or the next
/// failure tells it again.
class DownloadFaults {
  DownloadFaults(this._ref);
  final Ref _ref;

  /// The recorded file of [trackUuid] is not there.
  Future<void> missing(String trackUuid) => _tell(
    'Reconciling a missing download',
    (catalog) => catalog.reconcileTrack(trackUuid),
  );

  /// The file at [path] is there and does not play.
  Future<void> damaged(String trackUuid, String path) => _tell(
    'Marking a damaged download',
    (catalog) => catalog.markDamaged(trackUuid, path),
  );

  Future<void> _tell(
    String task,
    Future<void> Function(DownloadReconciliationService catalog) tell,
  ) async {
    if (!_ref.mounted) return;
    try {
      await tell(_ref.read(downloadReconciliationServiceProvider));
    } catch (error, stackTrace) {
      developer.log(
        '$task failed',
        name: 'QueuePlayer',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }
}
