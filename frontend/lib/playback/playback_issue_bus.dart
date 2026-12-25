import 'dart:async';
import 'dart:developer' as developer;

import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/playback/playback_engine.dart'
    show EngineCommandFailure;
import 'package:riverpod/riverpod.dart';

/// Something the playback model found while deciding or playing.
/// Resolvers return issues; only appliers (the playback core and
/// PlaybackRequests) publish them.
sealed class PlaybackIssue extends ValueEqual {
  const PlaybackIssue();
}

/// A recorded download whose file is not on disk. Found by an async stat;
/// playback falls back under the normal offline policy.
final class LocalFileMissing extends PlaybackIssue {
  const LocalFileMissing(this.trackUuid, this.path);
  final String trackUuid;
  final String path;

  @override
  List<Object?> get fields => [trackUuid, path];

  @override
  String toString() => 'LocalFileMissing($trackUuid, $path)';
}

/// How a source failure was classified. [missingLocalFile],
/// [damagedLocalFile], [gone] and [replacedOnServer] are confirmed and
/// recovered (a stream fallback online, a skip offline; gone always skips; a
/// replaced file is loaded anew). A transient stream failure is skipped only
/// offline; unknown never skips.
enum SourceFailureKind {
  missingLocalFile,

  /// The recorded download is on disk but failed to play. Not yet proof of
  /// damage: online it streams and is marked damaged only once that stream
  /// plays; offline it is skipped, unmarked.
  damagedLocalFile,
  gone,

  /// The server has another file for the track by now, and refuses the address
  /// of the one before. The new one is loaded in its place.
  replacedOnServer,
  transient,
  unknown,
}

/// A source failed to load or play, after classification.
final class PlaybackSourceFailed extends PlaybackIssue {
  const PlaybackSourceFailed(
    this.trackUuid,
    this.kind, {
    this.errorCode,
    this.errorMessage,
  });

  /// Null while the player only suspects the failure and cannot name its track.
  /// One that stopped playback is then published again with its track.
  final String? trackUuid;
  final SourceFailureKind kind;
  final int? errorCode;
  final String? errorMessage;

  @override
  List<Object?> get fields => [trackUuid, kind, errorCode, errorMessage];

  @override
  String toString() => 'PlaybackSourceFailed($trackUuid, $kind, $errorCode)';
}

/// An internal playback task failed (its error sink).
final class PlaybackTaskFailed extends PlaybackIssue {
  const PlaybackTaskFailed(this.task, this.error);
  final String task;
  final Object error;

  @override
  List<Object?> get fields => [task, error];

  @override
  String toString() => 'PlaybackTaskFailed($task, $error)';
}

/// A native engine command did not take effect. Published
/// by the playback core, which rebuilds from queue data when the engine
/// diverged. Carries identities only (no URL, token or path).
final class PlaybackEngineCommandFailed extends PlaybackIssue {
  const PlaybackEngineCommandFailed(this.failure);
  final EngineCommandFailure failure;

  @override
  List<Object?> get fields => [failure];

  @override
  String toString() => 'PlaybackEngineCommandFailed($failure)';
}

/// The playback issue stream and log.
class PlaybackIssueBus {
  final StreamController<PlaybackIssue> _controller =
      StreamController<PlaybackIssue>.broadcast();

  Stream<PlaybackIssue> get issues => _controller.stream;

  void publish(PlaybackIssue issue) {
    developer.log('Playback issue: $issue', name: 'PlaybackIssueBus');
    if (!_controller.isClosed) _controller.add(issue);
  }

  void dispose() => unawaited(_controller.close());
}

final playbackIssueBusProvider = Provider<PlaybackIssueBus>((ref) {
  final bus = PlaybackIssueBus();
  ref.onDispose(bus.dispose);
  return bus;
});
