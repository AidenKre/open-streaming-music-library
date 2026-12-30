import 'package:frontend/models/app/value_equal.dart';

/// Lifecycle state of a [ConversionJob], 1:1 with the backend's job status
/// enum. Prefixed `Conversion*` so the names do not collide with
/// `DownloadStatus`'s `Queued`/`Failed` where both are imported.
///
/// Value-equal (by type, plus [ConversionFailed.message] and
/// [ConversionFailed.retryable]) so the notifier can skip publishing a poll
/// result identical to its current state.
sealed class ConversionStatus extends ValueEqual {
  const ConversionStatus();

  @override
  List<Object?> get fields => const [];
}

class ConversionQueued extends ConversionStatus {
  const ConversionQueued();
}

class ConversionRunning extends ConversionStatus {
  const ConversionRunning();
}

class ConversionDone extends ConversionStatus {
  const ConversionDone();
}

class ConversionFailed extends ConversionStatus {
  final String message;

  /// Whether trying again can help, as the server says: null is unknown.
  final bool? retryable;
  const ConversionFailed({required this.message, this.retryable});

  @override
  List<Object?> get fields => [message, retryable];
}

class ConversionCancelled extends ConversionStatus {
  const ConversionCancelled();
}

/// Client-side snapshot of one backend conversion job (`JobResponse`).
class ConversionJob extends ValueEqual {
  final int jobId;
  final String uuidId;
  final String targetCodec;
  final String targetContainer;
  final int? targetBitrate;
  final ConversionStatus status;

  const ConversionJob({
    required this.jobId,
    required this.uuidId,
    required this.targetCodec,
    required this.targetContainer,
    required this.status,
    this.targetBitrate,
  });

  bool get isQueued => status is ConversionQueued;
  bool get isRunning => status is ConversionRunning;
  bool get isDone => status is ConversionDone;
  bool get isFailed => status is ConversionFailed;
  bool get isCancelled => status is ConversionCancelled;

  /// Still occupying a slot in the backend's scheduler.
  bool get isActive => !isTerminal;

  /// Reached an end state; polling for this job can stop.
  bool get isTerminal => switch (status) {
    ConversionQueued() || ConversionRunning() => false,
    ConversionDone() || ConversionFailed() || ConversionCancelled() => true,
  };

  ConversionJob withStatus(ConversionStatus status) => ConversionJob(
    jobId: jobId,
    uuidId: uuidId,
    targetCodec: targetCodec,
    targetContainer: targetContainer,
    targetBitrate: targetBitrate,
    status: status,
  );

  @override
  List<Object?> get fields => [
    jobId,
    uuidId,
    targetCodec,
    targetContainer,
    targetBitrate,
    status,
  ];

  factory ConversionJob.fromJson(Map<String, dynamic> json) {
    final status = switch (json['status'] as String) {
      'queued' => const ConversionQueued(),
      'running' => const ConversionRunning(),
      'done' => const ConversionDone(),
      'cancelled' => const ConversionCancelled(),
      'failed' => ConversionFailed(
        // No text of its own: the page shows its one fallback sentence.
        message: json['error_text'] as String? ?? '',
        retryable: json['retryable'] as bool?,
      ),
      final other => throw FormatException('unknown job status: $other'),
    };
    return ConversionJob(
      jobId: json['job_id'] as int,
      uuidId: json['uuid_id'] as String,
      targetCodec: json['target_codec'] as String,
      targetContainer: json['target_container'] as String,
      targetBitrate: json['target_bitrate'] as int?,
      status: status,
    );
  }
}
