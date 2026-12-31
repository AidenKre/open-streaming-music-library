import 'dart:async';

import 'package:frontend/models/history_event.dart';
import 'package:frontend/playback/playback_engine.dart';
import 'package:frontend/repositories/history_repository.dart';

/// A history store whose writes fail or wait on demand.
class FlakyHistory extends HistoryRepository {
  FlakyHistory(super.db);
  int failFinalizations = 0;

  /// Tracks whose listens cannot be saved for as long as they are in here.
  final refused = <String>{};
  @override
  Future<DraftFinalization> finalizeDraft(
    String bindingToken,
    HistoryEventPayload play,
  ) {
    if (failFinalizations > 0) {
      failFinalizations--;
      throw StateError('disk full');
    }
    if (refused.contains(play.entityRef)) throw StateError('disk full');
    return super.finalizeDraft(bindingToken, play);
  }

  int failFreezes = 0;
  @override
  Future<void> freezeDraft(
    String bindingToken,
    String listenUuid,
    HistoryEventPayload play,
  ) {
    if (failFreezes > 0) {
      failFreezes--;
      throw StateError('disk full');
    }
    return super.freezeDraft(bindingToken, listenUuid, play);
  }

  int failDeletes = 0;
  @override
  Future<void> deleteDraft(String bindingToken, String listenUuid) {
    if (failDeletes > 0) {
      failDeletes--;
      throw StateError('disk full');
    }
    return super.deleteDraft(bindingToken, listenUuid);
  }

  int failCheckpoints = 0;
  Completer<void>? checkpointGate;
  @override
  Future<void> checkpointDraft(String bindingToken, ListenDraft draft) async {
    final gate = checkpointGate;
    if (gate != null) await gate.future;
    if (failCheckpoints > 0) {
      failCheckpoints--;
      throw StateError('disk full');
    }
    return super.checkpointDraft(bindingToken, draft);
  }
}

/// Queue item [item] heard playing at [seconds] into it.
PlaybackObservation playingObservation(int sequence, int item, int seconds) =>
    PlaybackObservation(
      runtimeId: 1,
      sequence: sequence,
      playlistRevision: 1,
      source: EngineSourceIdentity(
        sourceId: item,
        sessionId: 1,
        itemId: item,
        trackUuid: 't$item',
      ),
      position: Duration(seconds: seconds),
      duration: null,
      playing: true,
      processingState: EngineProcessingState.ready,
      transitionCause: null,
      rate: 1.0,
      uncertain: false,
    );
