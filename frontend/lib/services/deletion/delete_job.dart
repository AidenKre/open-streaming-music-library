// The local view of one delete job, built from
// the durable submission and the server's receipts. In memory only.
import 'package:frontend/models/dto/library_tools_dtos.dart';

/// Where a job stands, as the user sees it.
enum DeleteJobPhase {
  /// Saved locally; not yet answered by the server.
  submitting,

  /// The answer was lost; the app is asking the server by the operation id
  /// before anything is sent again. A new submission is not possible.
  unconfirmed,

  /// The server refused the request for good ([DeleteJob.rejectionCode]).
  rejected,

  /// Accepted; no target started yet.
  accepted,

  /// Some targets are still being worked on.
  running,

  /// Every target was deleted (or was already deleted).
  completed,

  /// Finished; some targets were deleted and some were not.
  partial,

  /// Finished; no target was deleted.
  failed,

  /// Accepted, but the server no longer knows the job (its database was
  /// restored from an older backup): what happened to it is unknown. Not
  /// polled again; not finished, so it still holds a duplicate's other copy
  /// until it is given up ([DeleteJob.isGivenUp]).
  unknown;

  /// The phase of a job whose [status] is the server's; one this app does not
  /// know counts as running.
  factory DeleteJobPhase.fromStatus(String status) => switch (status) {
    'pending' => accepted,
    'running' => running,
    'succeeded' => completed,
    'partial' => partial,
    'failed' => failed,
    _ => running,
  };

  bool get isTerminal =>
      this == rejected ||
      this == completed ||
      this == partial ||
      this == failed;

  /// Whether the server lists the job among those it has finished.
  bool get hasReceipt => switch (this) {
    submitting || unconfirmed || accepted || running => false,
    rejected || unknown => false,
    completed || partial || failed => true,
  };

  /// Whether the server has not yet said that it takes or refuses the job.
  bool get awaitsAnswer => switch (this) {
    submitting || unconfirmed => true,
    accepted || running || completed => false,
    partial || rejected || failed || unknown => false,
  };

  /// Whether the job is over, or not followed any more, and some track may not
  /// have been deleted.
  bool get wentWrong => switch (this) {
    submitting || unconfirmed || accepted || running || completed => false,
    unknown || partial || rejected || failed => true,
  };
}

/// One target's outcome.
enum DeleteItemStatus {
  pending,
  running,
  deleted,
  alreadyDeleted,
  conflict,
  busy,
  failed,

  /// A status this client does not know (kept, never coerced).
  unrecognized;

  bool get isTerminal => switch (this) {
    pending || running || unrecognized => false,
    deleted || alreadyDeleted || conflict || busy || failed => true,
  };
}

class DeleteJobItem {
  const DeleteJobItem({
    required this.uuid,
    required this.baseRevision,
    required this.status,
    required this.rawStatus,
    required this.errorCode,
    required this.tombstoneRevision,
    required this.details,
    this.serverTitle,
    this.serverArtist,
    this.serverAlbum,
  });

  factory DeleteJobItem.fromDto(DeletionJobItemDto dto) => DeleteJobItem(
    uuid: dto.uuidId,
    baseRevision: dto.baseRevision,
    status: switch (dto.status) {
      'pending' => DeleteItemStatus.pending,
      'running' => DeleteItemStatus.running,
      'deleted' => DeleteItemStatus.deleted,
      'already_deleted' => DeleteItemStatus.alreadyDeleted,
      'conflict' => DeleteItemStatus.conflict,
      'busy' => DeleteItemStatus.busy,
      'failed' => DeleteItemStatus.failed,
      _ => DeleteItemStatus.unrecognized,
    },
    rawStatus: dto.status,
    errorCode: dto.error,
    tombstoneRevision: dto.tombstoneRevision,
    details: List.unmodifiable(dto.details),
    serverTitle: dto.title,
    serverArtist: dto.artist,
    serverAlbum: dto.album,
  );

  final String uuid;
  final int baseRevision;
  final DeleteItemStatus status;
  final String rawStatus;

  /// The server's closed error code (`not_found`, `conflict`, `busy`,
  /// `path_rejected`, `rename`, `recovery_required`, `internal_error`,
  /// `other_copy_gone`) or null.
  final String? errorCode;
  final int? tombstoneRevision;
  final List<String> details;

  /// The names the server copied when it accepted the job (null: it had
  /// none, or the server did not send them).
  final String? serverTitle, serverArtist, serverAlbum;

  /// Deleted, or already deleted.
  bool get isGone =>
      status == DeleteItemStatus.deleted ||
      status == DeleteItemStatus.alreadyDeleted;

  bool get masterMissing => details.contains('master_missing');

  /// Deleted; the server still has to reclaim storage.
  bool get storageCleanupPending => details.contains('storage_cleanup_pending');
}

class DeleteJob {
  const DeleteJob({
    required this.operationUuid,
    required this.phase,
    required this.targets,
    this.isGivenUp = false,
    this.items = const [],
    this.rejectionCode,
    this.rejectionMessage,
    this.createdAt,
    this.submittedAtMs,
  });

  /// The job as the server's [dto] has it, with the [targets] this app knows.
  factory DeleteJob.fromDto(
    DeletionJobDto dto,
    List<DeletionTargetDto> targets,
  ) => DeleteJob(
    operationUuid: dto.operationUuid,
    phase: DeleteJobPhase.fromStatus(dto.status),
    targets: targets,
    items: List.unmodifiable([
      for (final i in dto.items) DeleteJobItem.fromDto(i),
    ]),
    createdAt: dto.createdAt,
  );

  /// This job once the server no longer knows it: its last outcomes are stale.
  DeleteJob forgotten({required bool isGivenUp}) => DeleteJob(
    operationUuid: operationUuid,
    phase: DeleteJobPhase.unknown,
    isGivenUp: isGivenUp,
    targets: targets,
    createdAt: createdAt,
    submittedAtMs: submittedAtMs,
  );

  final String operationUuid;
  final DeleteJobPhase phase;

  /// Whether nothing more is awaited of a job whose end is
  /// [DeleteJobPhase.unknown]: the app was started again since the server
  /// accepted it.
  final bool isGivenUp;

  /// The frozen targets (uuid, base revision), in confirmation order; empty
  /// for a job known only from the server's receipt list until its first
  /// answer.
  final List<DeletionTargetDto> targets;

  /// The server's per-target outcomes (empty until accepted).
  final List<DeleteJobItem> items;
  final String? rejectionCode;

  /// The server's own sentence for a refusal it called final with a server
  /// error (`retryable: false`); null for any other refusal.
  final String? rejectionMessage;

  /// Unix seconds, from the server's receipt.
  final int? createdAt;

  /// When this device stored the submission (UTC milliseconds, from
  /// `durable_submissions.created_at`); null for a job built from the
  /// server's answer.
  final int? submittedAtMs;
}
