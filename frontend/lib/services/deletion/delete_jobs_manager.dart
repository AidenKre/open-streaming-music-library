// The delete-jobs model. A confirmed deletion is frozen into a durable
// submission of kind `track_deletion` (one operation UUID, sent exactly as
// stored). A lost answer is recovered status-first by that same UUID, never
// by minting a new operation. Passes run on a SingleFlightRunner paced by a
// BackoffSchedule and poll accepted jobs to their end. Every apply to the
// in-memory `jobs` is fenced by the binding token, and a target that newly
// reaches deleted asks for one `/changes` sync. No UI here, and no Drift
// table: jobs live in memory; only the submissions are durable.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/authenticated_client.dart';
import 'package:frontend/api/library_tools_api.dart';
import 'package:frontend/models/dto/library_tools_dtos.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/background/backoff_schedule.dart';
import 'package:frontend/services/background/single_flight_runner.dart';
import 'package:frontend/services/deletion/delete_job.dart';
import 'package:frontend/services/deletion/deletion_preview.dart';
import 'package:frontend/services/feature_providers.dart';
import 'package:frontend/services/operations/durable_submission.dart';
import 'package:frontend/services/operations/gate_wait.dart';
import 'package:frontend/services/operations/submission_failure_rules.dart';
import 'package:frontend/services/server_binding_gate.dart';
import 'package:uuid/uuid.dart';

/// Why server deletion can't be used right now.
enum DeleteJobsUnavailableReason {
  /// The server doesn't advertise `library_tools` (or advertises it
  /// malformed).
  notAdvertised,

  /// Only the cached capability is known (offline or the refresh failed).
  notConfirmedLive,

  /// The operator turned server deletion off.
  switchedOff,

  offline,

  /// No session binding (signed out, mid-reset).
  noSession,

  /// The connection to the server is not verified (yet), or is blocked.
  notConnected,

  /// The manager is closed (reset or scope change).
  closed,
}

class DeleteJobsUnavailable implements Exception {
  const DeleteJobsUnavailable(this.reason);
  final DeleteJobsUnavailableReason reason;

  @override
  String toString() => 'DeleteJobsUnavailable(${reason.name})';
}

/// [DeleteJobsManager.submit] of a preview that may not be confirmed, or
/// with a confirmed count that is not the preview's: nothing was written.
class DeletionNotConfirmable implements Exception {
  const DeletionNotConfirmable(this.message);
  final String message;

  @override
  String toString() => 'DeletionNotConfirmable($message)';
}

/// [DeleteJobsManager.submit] of a preview naming a track whose earlier
/// submission is still waiting for the server's answer: nothing was written.
class DeletionAwaitingAnswer implements Exception {
  const DeletionAwaitingAnswer();

  @override
  String toString() => 'DeletionAwaitingAnswer';
}

class DeleteJobsManager {
  /// The server's limit per job.
  static const maxTargetsPerJob = 100;

  static const submissionKind = trackDeletionSubmissionKind;

  DeleteJobsManager({
    required LibraryToolsApi api,
    required DurableSubmission submissions,
    required ServerBindingRepository binding,
    required ServerBindingGate gate,
    required Future<AdvertisedFeature<LibraryToolsFeature>?> Function() feature,
    required bool Function() isOffline,
    required Future<bool> Function() requestSync,
    Future<void> Function()? refreshCapabilities,
    String Function()? newUuid,
    Timer Function(Duration, void Function()) timer = Timer.new,
    BackoffSchedule? backoff,
  }) : _api = api,
       _submissions = submissions,
       _binding = binding,
       _gate = gate,
       _feature = feature,
       _isOffline = isOffline,
       _requestSync = requestSync,
       _refreshCapabilities = refreshCapabilities,
       _newUuid = newUuid ?? (() => const Uuid().v4()) {
    _runner = SingleFlightRunner(
      name: 'delete-jobs',
      pass: _runPass,
      backoff: backoff ?? BackoffSchedule(),
      timer: timer,
    );
  }

  final LibraryToolsApi _api;
  final DurableSubmission _submissions;
  final ServerBindingRepository _binding;
  final ServerBindingGate _gate;
  final Future<AdvertisedFeature<LibraryToolsFeature>?> Function() _feature;
  final bool Function() _isOffline;
  final Future<bool> Function() _requestSync;
  final Future<void> Function()? _refreshCapabilities;
  final String Function() _newUuid;
  late final SingleFlightRunner _runner;
  final _closing = Completer<void>();

  /// The bound server is verified again after another server's 401: a
  /// runner the 401 parked runs the next request.
  void resumeAfterBoundServerBack() => _runner.resumeParked();
  final _jobs = ValueNotifier<Map<String, DeleteJob>>(const {});
  final _acknowledged = ValueNotifier<Set<String>>(const {});
  final _followed = <String>{};

  /// The server's sentence for a send it refused for good with a server
  /// error, by operation UUID: kept from the failed send to the job it ends.
  final _finalRefusalSentences = <String, String>{};

  /// A followed job that could not be read, by operation UUID: sent once per
  /// failed read of a job this scope does not hold, so a screen that asked to
  /// see it can say it could not (a job held already shows what is known).
  /// Each failure carries why: the server could not be asked now
  /// ([FollowFailure.needsConnection]) or the read failed otherwise.
  final _followFailed = StreamController<FollowFailed>.broadcast(sync: true);
  Stream<FollowFailed> get followFailed => _followFailed.stream;
  final _submitting = Expando<Future<String>>('delete-submit');

  /// The binding token each preview was produced under: only previews this
  /// manager answered can be submitted, and only under that binding.
  final _producedUnder = Expando<String>('delete-preview-binding');
  bool _closed = false;

  /// Serializes [_submitNew]: the unresolved read and `prepare` of one submit
  /// finish before the next begins, so two previews sharing a track cannot
  /// both pass the awaiting-answer check.
  Future<void> _submitChain = Future.value();
  bool _syncNeeded = false;
  int _requestsInFlight = 0;

  /// A pass's wait for the server check; [quiesce] ends it.
  late final _gateWait = GateWait(gate: _gate, closing: _closing.future);

  /// The jobs this scope knows, by operation UUID.
  ValueListenable<Map<String, DeleteJob>> get jobs => _jobs;

  /// The operations of [jobs] whose end is no news to the person: dismissed,
  /// or over before they were first read from the history.
  ValueListenable<Set<String>> get acknowledged => _acknowledged;

  /// Asks the server what deleting [candidates] would do. Throws
  /// [DeleteJobsUnavailable] (nothing sent) without a live `library_tools`
  /// block with `server_delete`, offline, or without a session; an
  /// [ArgumentError] for an empty, oversized or repeated selection.
  Future<DeletionPreview> preview(List<DeletionCandidate> candidates) async {
    if (_closed) {
      throw const DeleteJobsUnavailable(DeleteJobsUnavailableReason.closed);
    }
    if (candidates.isEmpty ||
        candidates.length > maxTargetsPerJob ||
        {for (final c in candidates) c.uuid}.length != candidates.length) {
      throw ArgumentError.value(
        candidates.length,
        'candidates',
        '1-$maxTargetsPerJob distinct tracks required',
      );
    }
    final token = await _requireAvailable();
    // A person's own preview waits out a server check already in flight (an
    // app resume re-checks), up to ServerBindingGate.tokenWaitBound.
    await _gate.verdictSettled();
    if (_closed) {
      throw const DeleteJobsUnavailable(DeleteJobsUnavailableReason.closed);
    }
    if (_gate.state is! BindingVerified) {
      throw const DeleteJobsUnavailable(
        DeleteJobsUnavailableReason.notConnected,
      );
    }
    // An unknown revision (null) goes out as 0, only because
    // the server requires an integer. The verdict for it is always
    // revisionUnknown, and a job body never carries it.
    final answer = await _api.preview([
      for (final c in candidates)
        DeletionTargetDto(uuidId: c.uuid, baseRevision: c.baseRevision ?? 0),
    ], abortTrigger: _closing.future);
    final result = DeletionPreview.fromServer(candidates, answer);
    _producedUnder[result] = token;
    return result;
  }

  /// Freezes and submits the deletion of [preview]'s targets; returns the
  /// operation UUID. One operation per preview: a second call with the
  /// same preview returns the same operation and sends nothing new.
  Future<String> submit(
    DeletionPreview preview, {
    required int confirmedCount,
  }) async {
    if (_closed) {
      throw const DeleteJobsUnavailable(DeleteJobsUnavailableReason.closed);
    }
    if (!preview.confirmable) {
      throw const DeletionNotConfirmable('the preview is not confirmable');
    }
    if (confirmedCount != preview.count) {
      throw DeletionNotConfirmable(
        'confirmed $confirmedCount of ${preview.count} tracks',
      );
    }
    if (_producedUnder[preview] == null) {
      throw const DeletionNotConfirmable(
        'the preview was not produced by this manager',
      );
    }
    final existing = _submitting[preview];
    if (existing != null) return existing;
    final future = _submitNew(preview, confirmedCount);
    _submitting[preview] = future;
    try {
      return await future;
    } catch (_) {
      // A refused submit wrote nothing: the preview may be tried again.
      if (identical(_submitting[preview], future)) _submitting[preview] = null;
      rethrow;
    }
  }

  /// Whether any of [uuids] is in a job still being sent or whose answer was
  /// lost (submitting / unconfirmed).
  bool awaitingAnswer(Iterable<String> uuids) {
    final wanted = uuids.toSet();
    return _jobs.value.values.any(
      (j) =>
          (j.phase == DeleteJobPhase.submitting ||
              j.phase == DeleteJobPhase.unconfirmed) &&
          j.targets.any((t) => wanted.contains(t.uuidId)),
    );
  }

  /// Tracks a job known from the receipt list until it is finished. A job
  /// already known is read once more, so a finished one shows what the
  /// server says now (its storage clean-up may have finished since).
  /// A read that fails is announced on [followFailed].
  void follow(String operationUuid) {
    if (_closed) return;
    _followed.add(operationUuid);
    request('follow', bypassBackoff: true);
  }

  /// Acknowledges the end of a job that failed, ended in part or has no known
  /// end; does nothing for any other. The job stays in [jobs]: one with no
  /// known end still holds a duplicate's other copy.
  void dismiss(String operationUuid) {
    final phase = _jobs.value[operationUuid]?.phase;
    if (phase == null) return;
    if (phase.isTerminal || phase == DeleteJobPhase.unknown) {
      _acknowledge(operationUuid);
    }
  }

  void _acknowledge(String operationUuid) => _acknowledged.value =
      Set.unmodifiable({..._acknowledged.value, operationUuid});

  /// Statuses of a job the server has finished (`GET /tracks/deletions`).
  static const _finishedStatuses = {'succeeded', 'partial', 'failed'};

  /// Reads the server's list of unfinished jobs and loads every job not
  /// finished there (pending, running, or a status this app does not know) that
  /// [jobs] does not hold yet: a deletion accepted before a relaunch, or
  /// started on another device. The server lists a track until its deletion
  /// runs, so only this list says it is on its way out. True when the list
  /// and each such job were read; a read the binding does not allow now
  /// fails at once (false). Sends nothing that changes the server.
  Future<bool> loadUnfinished() async {
    if (_closed) return false;
    final token = (await _binding.current())?.localBindingId;
    if (token == null) return false;
    try {
      final listed = await _listUnfinished();
      if (listed == null) return false;
      final unfinished = [
        for (final j in listed)
          if (!_finishedStatuses.contains(j.status)) j.operationUuid,
      ];
      for (final op in unfinished) {
        if (_jobs.value.containsKey(op)) continue;
        final dto = await _api.getJob(op, abortTrigger: _closing.future);
        await _applyServerJob(token, dto, [
          for (final i in dto.items)
            DeletionTargetDto(uuidId: i.uuidId, baseRevision: i.baseRevision),
        ]);
      }
      // Polled to their end like this app's own jobs.
      if (_closed) return false;
      if (unfinished.isNotEmpty) request('unfinished');
      return true;
    } catch (_) {
      return false;
    }
  }

  /// The operation uuids of every job the server lists as unfinished
  /// (`GET /tracks/deletions?unfinished=true`, every page). Null when the
  /// list could not be read: offline, closed, no session, a failed page or
  /// a repeated cursor. Sends nothing that changes the server.
  Future<Set<String>?> unfinishedJobIds() async {
    if (_closed || _isOffline()) return null;
    if ((await _binding.current()) == null) return null;
    try {
      final listed = await _listUnfinished();
      return listed == null ? null : {for (final j in listed) j.operationUuid};
    } catch (_) {
      return null;
    }
  }

  /// Every page of the server's list of unfinished jobs; null on a cursor
  /// the server repeats. A failed read throws.
  Future<List<DeletionJobSummaryDto>?> _listUnfinished() async {
    final listed = <DeletionJobSummaryDto>[];
    final seen = <String>{};
    String? after;
    do {
      final page = await _api.listJobs(
        after: after,
        limit: 100, // the server's largest page
        unfinished: true,
        abortTrigger: _closing.future,
        waitForBinding: false,
      );
      listed.addAll(page.jobs);
      after = page.nextAfter;
      if (after != null && !seen.add(after)) return null;
    } while (after != null);
    return listed;
  }

  /// Requests a pass for [reason] (recovery edges bypass a pending backoff).
  void request(String reason, {bool bypassBackoff = false}) =>
      _runner.request(reason, bypassBackoff: bypassBackoff);

  /// Completes when no pass is running, or the running one waits for the
  /// binding gate.
  ///
  /// While a request waits for the server's answer, [idle] yields one event
  /// turn instead: a slow answer must not hold its callers.
  ///
  /// [waitForPass]: completes only when no pass runs or is queued to run at
  /// once, gate waits and answers included. A test seam: nothing in the app
  /// calls [idle]. The future never completes while a pass waits at the
  /// binding gate, until the gate opens or [quiesce] ends the wait. Never
  /// await it from inside a pass: the pass would wait for itself. A pending
  /// backoff retry is not waited for (this manager's passes ask for no
  /// timed rerun).
  Future<void> idle({bool waitForPass = false}) => waitForPass
      ? _runner.whenIdle()
      : _gateWait.waiting
      ? Future.value()
      : _requestsInFlight > 0
      ? Future<void>.delayed(Duration.zero)
      : Future.any([_runner.whenIdle(), _gateWait.nextWaitBegins]);

  bool get isClosed => _closed;

  /// Quiesce: no new pass or send; aborts gate waits; waits out the pass in
  /// flight. Idempotent.
  Future<void> quiesce() async {
    _closed = true;
    if (!_closing.isCompleted) _closing.complete();
    await _runner.quiesce();
    if (!_followFailed.isClosed) unawaited(_followFailed.close());
  }

  // ── The pass and its helpers ─────────────────────────────────────────

  /// The availability checks `preview` and `submit` share, in the order the
  /// tests pin: offline, the live `library_tools` block with `server_delete`,
  /// then the session. Returns the binding token; nothing is sent.
  Future<String> _requireAvailable() async {
    if (_isOffline()) {
      throw const DeleteJobsUnavailable(DeleteJobsUnavailableReason.offline);
    }
    final AdvertisedFeature<LibraryToolsFeature>? advertised;
    try {
      advertised = await _liveFeatureOrRefreshed();
    } on FeatureUnread {
      throw const DeleteJobsUnavailable(
        DeleteJobsUnavailableReason.notConfirmedLive,
      );
    }
    if (advertised == null) {
      throw const DeleteJobsUnavailable(
        DeleteJobsUnavailableReason.notAdvertised,
      );
    }
    if (featureForNetwork(advertised) == null) {
      throw const DeleteJobsUnavailable(
        DeleteJobsUnavailableReason.notConfirmedLive,
      );
    }
    if (!advertised.block.serverDelete) {
      throw const DeleteJobsUnavailable(
        DeleteJobsUnavailableReason.switchedOff,
      );
    }
    final token = (await _binding.current())?.localBindingId;
    if (token == null) {
      throw const DeleteJobsUnavailable(DeleteJobsUnavailableReason.noSession);
    }
    return token;
  }

  /// The feature as read; without a live block (a failed /app/info read
  /// leaves it cached or absent), as read again after one refresh.
  Future<AdvertisedFeature<LibraryToolsFeature>?>
  _liveFeatureOrRefreshed() async {
    AdvertisedFeature<LibraryToolsFeature>? advertised;
    try {
      advertised = await _feature();
    } on FeatureUnread {
      if (_refreshCapabilities == null) rethrow;
    }
    if (featureForNetwork(advertised) != null || _refreshCapabilities == null) {
      return advertised;
    }
    try {
      await _refreshCapabilities();
    } catch (_) {}
    return _feature();
  }

  Future<String> _submitNew(DeletionPreview preview, int confirmedCount) {
    final run = _submitChain.then(
      (_) => _submitNewSerial(preview, confirmedCount),
    );
    _submitChain = run.then<void>((_) {}, onError: (_) {});
    return run;
  }

  Future<String> _submitNewSerial(
    DeletionPreview preview,
    int confirmedCount,
  ) async {
    final token = await _requireAvailable();
    if (_producedUnder[preview] != token) {
      throw const DeletionNotConfirmable(
        'the preview was produced under another session',
      );
    }
    if (preview.targets.any((t) => t.baseRevision == null)) {
      throw const DeletionNotConfirmable('a target has no known revision');
    }
    if (_closed) {
      throw const DeleteJobsUnavailable(DeleteJobsUnavailableReason.closed);
    }
    // Durable rows, not just memory: this holds after a relaunch before any
    // pass ran. A lost answer is resolved status-first, never by resending.
    final pending = {
      for (final row in await _submissions.unresolved(
        bindingToken: token,
        kind: submissionKind,
      ))
        for (final t in _targetsOf(row.frozenBodyJson)) t.uuidId,
    };
    if (preview.targets.any((t) => pending.contains(t.uuid))) {
      throw const DeletionAwaitingAnswer();
    }
    final targets = [
      for (final t in preview.targets)
        DeletionTargetDto(uuidId: t.uuid, baseRevision: t.baseRevision!),
    ];
    final op = _newUuid();
    final body = DeletionJobRequestDto(
      operationUuid: op,
      targets: targets,
      confirmedCount: confirmedCount,
    ).toFrozenJson();
    final stored = await _submissions.prepare(
      kind: submissionKind,
      operationUuid: op,
      frozenBodyJson: body,
      bindingToken: token,
    );
    _putJob(
      DeleteJob(
        operationUuid: op,
        phase: DeleteJobPhase.submitting,
        targets: targets,
        submittedAtMs: stored.createdAtMs,
      ),
    );
    request('submit', bypassBackoff: true);
    return op;
  }

  Future<PassOutcome> _runPass(Set<String> reasons) async {
    if (_closed) return const PassDone();
    if (_isOffline()) {
      _reportFollowedNeedConnection();
      return const PassFailed(BackoffReason.offline);
    }
    // serverDelete off does not stop a pass: an accepted job stays readable.
    final AdvertisedFeature<LibraryToolsFeature>? advertised;
    try {
      advertised = await _liveFeatureOrRefreshed();
    } on FeatureUnread {
      return const PassFailed(BackoffReason.capabilityMissing);
    }
    if (featureForNetwork(advertised) == null) {
      return const PassFailed(BackoffReason.capabilityMissing);
    }
    try {
      // A receipt asked for is answered while the sign-in is checked; the
      // pass then waits and reads it once the connection is verified.
      if (_gate.state is! BindingVerified) _reportFollowedNeedConnection();
      final token = await _gateWait.token();
      if (token == null) return const PassDone();
      var retry = false;
      final handled = <String>{};
      for (final row in await _submissions.unresolved(
        bindingToken: token,
        kind: submissionKind,
      )) {
        final op = row.operationUuid;
        if (!_jobs.value.containsKey(op)) {
          await _apply(
            token,
            () => _putJob(
              DeleteJob(
                operationUuid: op,
                phase: row.state == SubmissionState.ambiguous
                    ? DeleteJobPhase.unconfirmed
                    : DeleteJobPhase.submitting,
                targets: _knownTargetsOf(row.frozenBodyJson),
                submittedAtMs: row.createdAtMs,
              ),
            ),
          );
        }
        final SubmissionOutcome outcome;
        try {
          outcome = await _sendOne(op);
        } on StatusQueryFailed catch (e, stackTrace) {
          Error.throwWithStackTrace(e.cause, stackTrace);
        }
        switch (outcome) {
          case SubmissionAccepted(:final receipt):
            final targets =
                _jobs.value[op]?.targets ?? _knownTargetsOf(row.frozenBodyJson);
            final DeletionJobDto dto;
            try {
              dto = DeletionJobDto.fromJson(receipt);
            } on FormatException {
              // Accepted with an unreadable receipt: known targets, no items;
              // not handled, so _poll reads it by uuid in this pass.
              await _apply(
                token,
                () => _putJob(
                  DeleteJob(
                    operationUuid: op,
                    phase: DeleteJobPhase.accepted,
                    targets: targets,
                    submittedAtMs: row.createdAtMs,
                  ),
                ),
              );
              continue;
            }
            await _applyServerJob(token, dto, targets);
            handled.add(op);
          case SubmissionRejected(:final code):
            await _apply(
              token,
              () => _putJob(
                DeleteJob(
                  operationUuid: op,
                  phase: DeleteJobPhase.rejected,
                  targets:
                      _jobs.value[op]?.targets ??
                      _knownTargetsOf(row.frozenBodyJson),
                  rejectionCode: code,
                  rejectionMessage: _finalRefusalSentences.remove(op),
                  submittedAtMs: row.createdAtMs,
                ),
              ),
            );
          case SubmissionAmbiguous(:final cause):
            final parked = isUnauthorized(
              cause is StatusQueryFailed ? cause.cause : cause,
            );
            await _apply(token, () {
              final j = _jobs.value[op];
              if (j != null && j.phase == DeleteJobPhase.submitting) {
                _putJob(
                  DeleteJob(
                    operationUuid: op,
                    phase: DeleteJobPhase.unconfirmed,
                    targets: j.targets,
                    submittedAtMs: j.submittedAtMs,
                  ),
                );
              }
            });
            if (parked) return const PassParked();
            retry = true;
          case SubmissionFenced():
            return const PassDone();
        }
      }
      final pollOutcome = await _poll(token, skip: handled);
      if (pollOutcome == _PollOutcome.parked) return const PassParked();
      if (_syncNeeded && !_closed) {
        _syncNeeded = false;
        try {
          if (!await _requestSync()) _syncNeeded = true;
        } catch (_) {
          // A failed sync request never fails the pass, but the sync stays
          // owed until one runs.
          _syncNeeded = true;
        }
      }
      // A sync still owed (it did not run) is retried under the backoff.
      return retry || pollOutcome == _PollOutcome.more || _syncNeeded
          ? const PassFailed(BackoffReason.transient)
          : const PassDone();
    } on BindingFencedException {
      return const PassDone();
    } on BindingGateClosedException {
      return const PassDone();
    } on LibraryToolsRequestAborted {
      return const PassDone();
    } on SubmissionClosed {
      return const PassDone();
    } on ServerInstanceChangedException {
      return const PassFailed(BackoffReason.offline);
    }
  }

  /// Applies the server's [dto] inside the fence; a target that newly
  /// reached deleted/already_deleted asks for one `/changes` sync.
  Future<void> _applyServerJob(
    String token,
    DeletionJobDto dto,
    List<DeletionTargetDto> targets,
  ) => _apply(token, () {
    final job = DeleteJob.fromDto(dto, targets);
    final held = _jobs.value[job.operationUuid];
    final before = {
      for (final i in held?.items ?? const <DeleteJobItem>[]) i.uuid: i.isGone,
    };
    if (job.items.any((i) => i.isGone && before[i.uuid] != true)) {
      _syncNeeded = true;
    }
    final opened = held == null && _followed.contains(job.operationUuid);
    if (opened && job.phase.isTerminal) _acknowledge(job.operationUuid);
    _putJob(job);
  });

  /// Tells [followFailed] that followed job [op] could not be read, when this
  /// scope holds no job for it (one it holds is shown as it is).
  void _reportFollowFailure(
    String op, [
    FollowFailure reason = FollowFailure.unreadable,
  ]) {
    if (_closed || _jobs.value[op] != null) return;
    if (!_followFailed.isClosed) {
      _followFailed.add((operationUuid: op, reason: reason));
    }
  }

  /// Tells [followFailed] that each followed job this scope does not hold
  /// cannot be read now: the pass cannot ask the server (offline, or the
  /// connection not verified). It stays followed and is read when a pass can.
  void _reportFollowedNeedConnection() {
    for (final op in _followed) {
      _reportFollowFailure(op, FollowFailure.needsConnection);
    }
  }

  /// A read of [op] failed (not for lack of a connection). Reports it once;
  /// a followed job this scope does not hold open is read once, so it stops
  /// being followed (the person's Retry follows it again). Returns whether the
  /// pass must retry: true only for a job this scope holds accepted or running.
  bool _readFailed(String op) {
    _reportFollowFailure(op);
    final phase = _jobs.value[op]?.phase;
    if (phase == DeleteJobPhase.accepted || phase == DeleteJobPhase.running) {
      return true;
    }
    _followed.remove(op);
    return false;
  }

  /// Polls every accepted or running job, except those the submission step
  /// just answered, and reads every followed one once.
  Future<_PollOutcome> _poll(String token, {required Set<String> skip}) async {
    final ops = <String>[
      for (final j in _jobs.value.values)
        if (j.phase == DeleteJobPhase.accepted ||
            j.phase == DeleteJobPhase.running)
          if (!skip.contains(j.operationUuid)) j.operationUuid,
    ];
    for (final op in _followed) {
      if (!ops.contains(op)) ops.add(op);
    }
    var failed = false;
    for (final op in ops) {
      final DeletionJobDto dto;
      _requestsInFlight++;
      try {
        dto = await _api.getJob(op, abortTrigger: _closing.future);
      } on ApiException catch (e) {
        if (e.statusCode == 401) {
          _reportFollowFailure(op, FollowFailure.needsConnection);
          return _PollOutcome.parked;
        }
        if (e.statusCode == 404 && e.errorCode == 'deletion_job_not_found') {
          // A followed job is read once, found or not.
          _followed.remove(op);
          final known = _jobs.value[op];
          if (known == null) {
            _reportFollowFailure(op);
            continue;
          }
          if (known.phase == DeleteJobPhase.accepted ||
              known.phase == DeleteJobPhase.running) {
            // The server no longer knows a job it accepted (a restored
            // database): its outcome is unknown and asking again cannot
            // help. The last outcomes read are dropped as stale.
            await _apply(
              token,
              () => _putJob(
                DeleteJob(
                  operationUuid: op,
                  phase: DeleteJobPhase.unknown,
                  targets: known.targets,
                  createdAt: known.createdAt,
                  submittedAtMs: known.submittedAtMs,
                ),
              ),
            );
            continue;
          }
        }
        if (_readFailed(op)) failed = true;
        continue;
      } on NetworkException {
        if (_readFailed(op)) failed = true;
        continue;
      } on TokenWithheldException {
        // Nothing was sent (the server is not verified): this job is skipped
        // for this pass, the others are still polled.
        failed = true;
        _reportFollowFailure(op, FollowFailure.needsConnection);
        continue;
      } on TimeoutException {
        if (_readFailed(op)) failed = true;
        continue;
      } on FormatException {
        // An unreadable answer: this job keeps its state.
        if (_readFailed(op)) failed = true;
        continue;
      } finally {
        _requestsInFlight--;
      }
      await _applyServerJob(
        token,
        dto,
        _jobs.value[op]?.targets ??
            [
              for (final i in dto.items)
                DeletionTargetDto(
                  uuidId: i.uuidId,
                  baseRevision: i.baseRevision,
                ),
            ],
      );
      _followed.remove(op);
    }
    final open = _jobs.value.values.any(
      (j) =>
          j.phase == DeleteJobPhase.accepted ||
          j.phase == DeleteJobPhase.running,
    );
    return failed || open ? _PollOutcome.more : _PollOutcome.done;
  }

  Future<SubmissionOutcome> _sendOne(String op) async {
    _requestsInFlight++;
    try {
      return await _sendOneUntracked(op);
    } finally {
      _requestsInFlight--;
    }
  }

  Future<SubmissionOutcome> _sendOneUntracked(String op) => _submissions.submit(
    op,
    send: (r) async {
      try {
        return (await _api.createJob(
          r.frozenBodyJson!,
          abortTrigger: Future.any([r.abortSignal, _closing.future]),
        )).toJson();
      } on DeletionReceiptUnreadable {
        // The server holds the job; only its receipt is unknown. An empty
        // receipt records the submission accepted, so it is never resent.
        return <String, dynamic>{};
      }
    },
    status: (op) async {
      try {
        final job = await _api.getJob(op, abortTrigger: _closing.future);
        return StatusAccepted(job.toJson());
      } on ApiException catch (e) {
        if (e.statusCode == 404 && e.errorCode == 'deletion_job_not_found') {
          return const StatusAbsent();
        }
        throw StatusQueryFailed(e);
      } catch (e) {
        if (e is ServerInstanceChangedException ||
            e is LibraryToolsRequestAborted) {
          rethrow;
        }
        throw StatusQueryFailed(e);
      }
    },
    onFailure: (e) => switch (e) {
      // A failed status query never settles the operation as refused.
      StatusQueryFailed(:final cause) =>
        _commonFailure(cause) ??
            SubmissionAmbiguousAs(
              cause is ApiException && cause.statusCode == 401
                  ? cause.errorCode ?? 'http_401'
                  : 'status_unavailable',
            ),
      // A refused deletion is final whatever `retryable` says.
      _ => _commonFailure(e) ?? refusalIsFinal(e) ?? _finalServerRefusal(op, e),
    },
  );

  /// A server error that says `retryable: false` and carries the server's
  /// sentence (a library folder the server may not enter) will not pass by
  /// itself: final for a deletion, which must not be carried out days later.
  /// The sentence is kept for the job. Any other server error stays
  /// ambiguous.
  SubmissionFailureDisposition? _finalServerRefusal(String op, Object e) {
    if (e is! ApiException || e.statusCode < 500) return null;
    final sentence = e.finalRefusalMessage;
    if (sentence == null) return null;
    _finalRefusalSentences[op] = sentence;
    return SubmissionTerminal(e.errorCode ?? 'http_${e.statusCode}');
  }

  void _putJob(DeleteJob job) {
    if (_closed) return;
    _jobs.value = Map.unmodifiable({..._jobs.value, job.operationUuid: job});
  }

  /// A write to [jobs] from a pass: a no-op once the binding changed. The
  /// binding is checked in its fence (a transaction) and the write follows
  /// it: a listener of [jobs] that reads the database (Manage library reads
  /// the titles) must not run inside a transaction that closes under it.
  Future<void> _apply(String token, void Function() write) async {
    await _binding.runFenced(token, () async {});
    if (!_closed) write();
  }

  /// The targets of a stored request; a [FormatException] when the stored
  /// text cannot be read (a submit then sends nothing new).
  static List<DeletionTargetDto> _targetsOf(String? frozenBodyJson) =>
      frozenBodyJson == null
      ? const []
      : DeletionJobRequestDto.targetsOfFrozenJson(frozenBodyJson);

  /// [_targetsOf] for a pass: a stored request that cannot be read has no
  /// known targets. The pass still sends it as stored (the server's answer
  /// settles it) and goes on with the other rows.
  static List<DeletionTargetDto> _knownTargetsOf(String? frozenBodyJson) {
    try {
      return _targetsOf(frozenBodyJson);
    } on FormatException {
      return const [];
    }
  }

  static SubmissionFailureDisposition? _commonFailure(Object e) => switch (e) {
    // TokenWithheldException: nothing was sent, the row stays as it was and
    // the pass's retry sends it later.
    ServerInstanceChangedException() ||
    LibraryToolsRequestAborted() ||
    TokenWithheldException() => const LeaveSubmissionUntouched(),
    _ => null,
  };
}

enum _PollOutcome { done, more, parked }

/// Why a followed job could not be read.
enum FollowFailure {
  /// The server cannot be asked now: not connected, or the sign-in is not
  /// verified (a withheld token, or a 401 that parks the pass).
  needsConnection,

  /// Any other failed read.
  unreadable,
}

/// A followed job that could not be read, and why.
typedef FollowFailed = ({String operationUuid, FollowFailure reason});
