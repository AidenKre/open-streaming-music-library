import 'package:flutter/foundation.dart';

/// Lifecycle state of a [ConversionJob], 1:1 with the backend's job status
/// enum. Prefixed `Conversion*` so the names do not collide with
/// `DownloadStatus`'s `Queued`/`Failed` where both are imported.
///
/// Value-equal (by type, plus [ConversionFailed.message] and
/// [ConversionFailed.retryable]) so the notifier can skip publishing a poll
/// result identical to its current state.
sealed class ConversionStatus {
  const ConversionStatus();

  @override
  bool operator ==(Object other) =>
      identical(this, other) || other.runtimeType == runtimeType;

  @override
  int get hashCode => runtimeType.hashCode;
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
  bool operator ==(Object other) =>
      other is ConversionFailed &&
      other.message == message &&
      other.retryable == retryable;

  @override
  int get hashCode => Object.hash(ConversionFailed, message, retryable);
}

class ConversionCancelled extends ConversionStatus {
  const ConversionCancelled();
}

/// Client-side snapshot of one backend conversion job (`JobResponse`).
@immutable
class ConversionJob {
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
  bool get isActive => isQueued || isRunning;

  /// Reached an end state; polling for this job can stop.
  bool get isTerminal => isDone || isFailed || isCancelled;

  ConversionJob withStatus(ConversionStatus status) => ConversionJob(
    jobId: jobId,
    uuidId: uuidId,
    targetCodec: targetCodec,
    targetContainer: targetContainer,
    targetBitrate: targetBitrate,
    status: status,
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ConversionJob &&
          other.jobId == jobId &&
          other.uuidId == uuidId &&
          other.targetCodec == targetCodec &&
          other.targetContainer == targetContainer &&
          other.targetBitrate == targetBitrate &&
          other.status == status;

  @override
  int get hashCode => Object.hash(
    jobId,
    uuidId,
    targetCodec,
    targetContainer,
    targetBitrate,
    status,
  );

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
