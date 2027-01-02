import 'dart:developer' as developer;

import 'package:frontend/playback/local_source_policy.dart';
import 'package:frontend/playback/playback_engine.dart';
import 'package:frontend/services/download/download_reconciliation_service.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:riverpod/riverpod.dart';

/// Finds out which downloaded files do not play, and tells the catalog. Nothing
/// it tells fails: playback goes on without it, and the next resume or the next
/// failure tells it again.
class DownloadFaults {
  DownloadFaults(this._ref);
  final Ref _ref;

  /// A download that failed to play online and now streams, waiting for
  /// evidence before it is marked damaged: the stream of
  /// the same item playing shows the device can play audio, so the file is
  /// at fault. Anything else (the stream fails too, the user moves on, a new
  /// session) drops the suspicion without a mark, so a platform failure can
  /// never mark downloads. Offline nothing is suspected or marked.
  ({int sessionId, int itemId, String trackUuid, String path})? _suspect;

  LocalSourcePolicy get _sources => _ref.read(localSourcePolicyProvider);

  void suspect(int sessionId, int itemId, String trackUuid, String path) {
    dropSuspicion();
    _sources.suspect(trackUuid, path);
    _suspect = (
      sessionId: sessionId,
      itemId: itemId,
      trackUuid: trackUuid,
      path: path,
    );
  }

  void dropSuspicion() {
    final suspect = _suspect;
    if (suspect == null) return;
    _suspect = null;
    _sources.clearSuspect(suspect.trackUuid, suspect.path);
  }

  /// A stream failed. When it stood in for a suspected download, there is no
  /// evidence against the file. Whether it did.
  bool streamFailed(int sessionId, int itemId) {
    final standsIn =
        _suspect?.sessionId == sessionId && _suspect?.itemId == itemId;
    if (standsIn) dropSuspicion();
    return standsIn;
  }

  /// Gives [run] the mark to write when [observation] confirms the suspicion:
  /// the stream standing in for the download plays, so the file is damaged. No
  /// reset drops it any more, and it stays until the mark is written, so no
  /// rebuild meanwhile returns to the file.
  void observe(
    PlaybackObservation observation,
    int? sessionId,
    void Function(Future<void> Function() mark) run,
  ) {
    final suspect = _suspect;
    final source = observation.source;
    if (suspect == null ||
        source == null ||
        !observation.playing ||
        observation.processingState != EngineProcessingState.ready ||
        sessionId != suspect.sessionId ||
        source.itemId != suspect.itemId ||
        source.localPath != null) {
      return;
    }
    _suspect = null;
    final sources = _sources;
    run(() async {
      await damaged(suspect.trackUuid, suspect.path);
      sources.clearSuspect(suspect.trackUuid, suspect.path);
    });
  }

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
