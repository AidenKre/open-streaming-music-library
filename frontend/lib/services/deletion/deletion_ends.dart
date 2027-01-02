import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;

import 'package:frontend/models/dto/library_tools_dtos.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/deletion/delete_job.dart';
import 'package:frontend/services/operations/durable_submission.dart';

/// The jobs of this device that the server answered and whose end the person
/// has not dismissed, kept in their submissions over a restart of the app. A
/// completed job is dealt with by itself, and one that the server has
/// [forgotten] once it was told after a restart.
class DeletionEnds {
  DeletionEnds(this._submissions, this._binding);

  final DurableSubmission _submissions;
  final ServerBindingRepository _binding;

  bool _restored = false;

  /// The jobs that [restore] gave.
  final _kept = <String>{};
  Future<void> _writes = Future.value();

  /// Completes when every [dealtWith] so far is written.
  Future<void> get settled => _writes;

  /// Gives [show] the kept jobs of the current sign-in by operation UUID,
  /// oldest first; once, and again only when there was no sign-in.
  Future<void> restore(void Function(Map<String, DeleteJob> jobs) show) async {
    if (_restored) return;
    final token = (await _binding.current())?.localBindingId;
    if (token == null) return;
    final kept = await _submissions.endsNotDealtWith(
      bindingToken: token,
      kind: trackDeletionSubmissionKind,
    );
    if ((await _binding.current())?.localBindingId != token) return;
    _restored = true;
    if (kept.isEmpty) return;
    _kept.addAll([for (final record in kept) record.operationUuid]);
    show({for (final record in kept) record.operationUuid: _jobOf(record)});
  }

  /// Keeps the server's last answer about a job that is over.
  Future<void> keep(DeletionJobDto dto) async {
    final phase = DeleteJobPhase.fromStatus(dto.status);
    if (!phase.isTerminal) return;
    await _submissions.keepReceipt(dto.operationUuid, dto.toJson());
    if (phase == DeleteJobPhase.completed) {
      await _submissions.markEndDealtWith(dto.operationUuid);
    }
  }

  /// The server knows nothing of [operationUuid] any more. True when the job is
  /// from before this start of the app: it is not restored again then.
  bool forgotten(String operationUuid) {
    if (!_kept.contains(operationUuid)) return false;
    dealtWith(operationUuid);
    return true;
  }

  /// Nothing more is to be told of the end of [operationUuid] after a restart.
  void dealtWith(String operationUuid) {
    Future<void> write() async {
      try {
        await _submissions.markEndDealtWith(operationUuid);
      } on Object catch (e) {
        // The end is then told once more after the next start.
        developer.log('${e.runtimeType}', name: 'DeletionEnds');
      }
    }

    _writes = Future.wait([_writes, write()]);
  }

  static DeleteJob _jobOf(SubmissionRecord record) {
    final targets = knownDeletionTargets(record.frozenBodyJson);
    final accepted = record.state == SubmissionState.accepted;
    if (accepted) {
      try {
        return DeleteJob.fromDto(
          DeletionJobDto.fromJson(jsonDecode(record.receiptJson ?? '')),
          targets,
        );
      } on FormatException {
        // An accepted job without a readable receipt: the next poll reads it.
      }
    }
    return DeleteJob(
      operationUuid: record.operationUuid,
      phase: accepted ? DeleteJobPhase.accepted : DeleteJobPhase.rejected,
      targets: targets,
      rejectionCode: accepted ? null : record.errorCode,
      rejectionMessage: record.refusalSentence,
      submittedAtMs: record.createdAtMs,
    );
  }
}

/// The job of [row], which the server has not answered.
DeleteJob unansweredDeletion(SubmissionRecord row) => DeleteJob(
  operationUuid: row.operationUuid,
  phase: row.state == SubmissionState.ambiguous
      ? DeleteJobPhase.unconfirmed
      : DeleteJobPhase.submitting,
  targets: knownDeletionTargets(row.frozenBodyJson),
  submittedAtMs: row.createdAtMs,
);

/// The targets of a stored request; a [FormatException] when the stored
/// text cannot be read (a submit then sends nothing new).
List<DeletionTargetDto> frozenDeletionTargets(String? frozenBodyJson) =>
    frozenBodyJson == null
    ? const []
    : DeletionJobRequestDto.targetsOfFrozenJson(frozenBodyJson);

/// [frozenDeletionTargets], with no known targets when the stored request
/// cannot be read.
List<DeletionTargetDto> knownDeletionTargets(String? frozenBodyJson) {
  try {
    return frozenDeletionTargets(frozenBodyJson);
  } on FormatException {
    return const [];
  }
}
