// The transfer loops of the upload manager: which allocated items are sent
// now, the one PUT of each with its stall watchdog, the pacing after a
// refusal, and the bytes sent per item. Model code: no UI. The
// manager hands in what its other code also reads (cancel requests, the
// instance flag, the closing signal) as callbacks.
import 'dart:async';
import 'dart:developer' as developer;

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart' show ValueListenable, ValueNotifier;
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/authenticated_client.dart';
import 'package:frontend/api/uploads_api.dart';
import 'package:frontend/models/binding_errors.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/models/library_permission_text.dart'
    show libraryPermissionDeniedCode;
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/services/background/backoff_schedule.dart';
import 'package:frontend/services/clock.dart';
import 'package:frontend/services/operations/durable_submission.dart';
import 'package:frontend/services/operations/submission_failure_rules.dart';
import 'package:frontend/services/server_binding_gate.dart';
import 'package:frontend/services/uploads/forgotten_uploads.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:frontend/services/uploads/upload_manager.dart';
import 'package:frontend/services/uploads/upload_run_store.dart';
import 'package:frontend/services/uploads/upload_source.dart';

class TransferExecutor {
  TransferExecutor({
    required UploadsApi api,
    required UploadIntentStore intents,
    required DurableSubmission submissions,
    required UploadRunStore runs,
    required Clock clock,
    required String Function() newUuid,
    required Future<FileUploadSource> Function(
      String path, {
      String? displayName,
    })
    openSource,
    required BackoffSchedule transferBackoff,
    required Future<void> closing,
    required bool Function() isClosed,
    required bool Function(String itemUuid) cancelRequested,
    required bool Function(String runId) runHeld,
    required bool Function() instanceChanged,
    required void Function() onInstanceChanged,
    required void Function() onAuthParked,
    required void Function(String reason) requestPass,
    Timer Function(Duration, void Function()) timer = Timer.new,
  }) : _api = api,
       _intents = intents,
       _submissions = submissions,
       _runs = runs,
       _clock = clock,
       _newUuid = newUuid,
       _openSource = openSource,
       _transferBackoff = transferBackoff,
       _closing = closing,
       _isClosed = isClosed,
       _cancelRequested = cancelRequested,
       _runHeld = runHeld,
       _instanceChanged = instanceChanged,
       _onInstanceChanged = onInstanceChanged,
       _onAuthParked = onAuthParked,
       _requestPass = requestPass,
       _timer = timer;

  final UploadsApi _api;
  final UploadIntentStore _intents;
  final DurableSubmission _submissions;
  final UploadRunStore _runs;
  final Clock _clock;
  final String Function() _newUuid;
  final Future<FileUploadSource> Function(String path, {String? displayName})
  _openSource;
  final BackoffSchedule _transferBackoff;
  final Future<void> _closing;
  final bool Function() _isClosed;
  final bool Function(String itemUuid) _cancelRequested;

  /// A run being cancelled now: none of its transfers starts.
  final bool Function(String runId) _runHeld;
  final bool Function() _instanceChanged;
  final void Function() _onInstanceChanged;
  final void Function() _onAuthParked;
  final void Function(String reason) _requestPass;
  final Timer Function(Duration, void Function()) _timer;

  /// The transferring items with the bytes sent as each was first reported.
  /// It changes when an item starts or ends its transfer and not with each
  /// chunk: a chunk's bytes are [progressOf]'s, so a chunk rebuilds no page.
  ValueListenable<Map<String, int>> get progress => _progress;

  /// Bytes sent so far by [itemUuid]'s transfer; null while it is not
  /// transferring (unknown, never 0). A chunk notifies this item's
  /// listeners only, so a row listening to it rebuilds alone. The notifier
  /// of an ended transfer nobody listens to is released.
  ValueListenable<int?> progressOf(String itemUuid) =>
      _progressOf.putIfAbsent(itemUuid, _ItemProgress.new);

  final _progress = ValueNotifier<Map<String, int>>(const {});
  final _progressOf = <String, _ItemProgress>{};

  /// How many items hold a progress notifier now.
  int get progressNotifierCount => _progressOf.length;

  /// Running transfers: item UUID → that transfer's own abort.
  final _running = <String, Completer<void>>{};

  /// How many transfers run now.
  int get running => _running.length;

  /// The running transfer futures, awaited by [close].
  final _transfers = <String, Future<void>>{};

  /// Items whose running PUT the watchdog aborted.
  final _stalled = <String>{};

  /// Each loop is a slot, numbered from 0: no transfer starts on a slot
  /// before its time here (UTC ms), after a busy or failed send. Kept in
  /// memory only: a rebuilt manager has none, and the server's next busy
  /// answer sets it again.
  final _slotNotBefore = <int, int>{};

  /// The slot each running transfer holds.
  final _slotOf = <String, int>{};

  /// A refused file waits for the slot it was refused on, not for another.
  final _pinnedTo = <String, int>{};

  /// When the last [dispatch] left a startable file unstarted for want of a
  /// slot that may send now, the time (UTC ms) the earliest waiting slot may
  /// send again; null when nothing is held back for a wait.
  int? _heldUntilMs;

  /// The server still holds an earlier transfer of the file. Such a file
  /// gives its slot to the next file and waits on its own.
  static const _transferInProgressCode = 'upload_transfer_in_progress';

  /// The growing waits of a file the server still holds, one step per such
  /// answer in a row (then the last step).
  static const _heldByServerWaits = [
    Duration(seconds: 5),
    Duration(seconds: 15),
    Duration(seconds: 30),
    Duration(minutes: 1),
    Duration(minutes: 2),
    Duration(minutes: 5),
  ];

  /// Files the server still holds: item UUID → such answers in a row.
  final _heldAnswers = <String, int>{};

  /// Files the server still holds: item UUID → the time (UTC ms) it may be
  /// asked again.
  final _heldNotBefore = <String, int>{};

  /// Asks for a pass when the earliest held file may be asked again. Its
  /// own timer, not the pass's wait: the passes and the poll go on.
  Timer? _heldTimer;

  /// The time (UTC ms) [_heldTimer] is armed for.
  int? _heldTimerAt;

  void _askHeldAt(int? at) {
    if (at != null && at == _heldTimerAt && _heldTimer!.isActive) return;
    _heldTimer?.cancel();
    _heldTimer = null;
    _heldTimerAt = null;
    if (at == null || _isClosed()) return;
    _heldTimerAt = at;
    _heldTimer = _timer(Duration(milliseconds: at - _clock.nowUtcMs()), () {
      if (!_isClosed()) _requestPass('heldAgain');
    });
  }

  /// Ends [itemUuid]'s running PUT (the user cancelled it).
  void abort(String itemUuid) {
    final abort = _running[itemUuid];
    if (abort != null && !abort.isCompleted) abort.complete();
  }

  /// Ends every running PUT and its watchdog.
  void abortAll() {
    for (final abort in _running.values) {
      if (!abort.isCompleted) abort.complete();
    }
  }

  /// Ends every running PUT and waits until each transfer has finished.
  Future<void> close() async {
    _askHeldAt(null);
    abortAll();
    await Future.wait(_transfers.values.toList());
  }

  /// The time left before a file that the last [dispatch] could not start
  /// may start (the earliest waiting loop's), or null when none is held
  /// back for a wait.
  Duration? transferWait() {
    final until = _heldUntilMs;
    if (until == null) return null;
    final remaining = until - _clock.nowUtcMs();
    if (remaining <= 0) {
      _heldUntilMs = null;
      return null;
    }
    return Duration(milliseconds: remaining);
  }

  bool _slotWaits(int slot, int now) {
    final until = _slotNotBefore[slot];
    return until != null && until > now;
  }

  /// The first slot that may send [itemUuid] now, or null. A file refused
  /// on a slot waits for that slot until its time has passed.
  int? _slotFor(String itemUuid, int slots) {
    final now = _clock.nowUtcMs();
    final pinned = _pinnedTo[itemUuid];
    if (pinned != null) {
      if (_slotWaits(pinned, now)) return null;
      _pinnedTo.remove(itemUuid);
    }
    final held = _slotOf.values.toSet();
    for (var slot = 0; slot < slots; slot++) {
      if (!held.contains(slot) && !_slotWaits(slot, now)) return slot;
    }
    return null;
  }

  /// The time (UTC ms) the earliest waiting slot below [slots] may send
  /// again, or null when none waits.
  int? _earliestSlotWait(int slots) {
    final now = _clock.nowUtcMs();
    final held = _slotOf.values.toSet();
    int? earliest;
    for (var slot = 0; slot < slots; slot++) {
      if (held.contains(slot) || !_slotWaits(slot, now)) continue;
      final until = _slotNotBefore[slot]!;
      if (earliest == null || until < earliest) earliest = until;
    }
    return earliest;
  }

  /// The slot [itemUuid] holds waits [delay] before it sends again, and the
  /// file waits for it.
  void _slotWaitsFor(String itemUuid, Duration delay) {
    final slot = _slotOf[itemUuid];
    if (slot == null) return;
    _slotNotBefore[slot] = _clock.nowUtcMs() + delay.inMilliseconds;
    _pinnedTo[itemUuid] = slot;
  }

  /// Starts transfers for `allocated` and `transferring` intents (the latter
  /// were interrupted; their submission resolves status-first) on the slots
  /// that may send now: at most `receives_per_device` at once, each slot
  /// with its own wait. A missing `receives_per_device` means one at a time.
  Future<void> dispatch(String bindingToken, UploadLimits limits) async {
    if (_isClosed()) return;
    _releaseUnusedProgress();
    // Unknown is one at a time; a known 0 is no transfer now.
    final slots = limits.receivesPerDevice ?? 1;
    final now = _clock.nowUtcMs();
    _slotNotBefore.removeWhere((_, until) => until <= now);
    _pinnedTo.removeWhere((_, slot) => !_slotNotBefore.containsKey(slot));
    var unstarted = false;
    int? heldUntil; // the earliest time a file the server holds is asked
    final startable = await _intents.forBindingInStates(
      bindingToken,
      UploadStateGroup.awaitingBytes.states,
    );
    final ids = {for (final i in startable) i.itemUuid};
    _heldAnswers.removeWhere((id, _) => !ids.contains(id));
    _heldNotBefore.removeWhere((id, _) => !ids.contains(id));
    // A run waiting for its folder starts no transfer until the pick.
    final waitingForFolder = startable.any((i) => i.runId != null)
        ? {
            for (final r in await _runs.forBinding(bindingToken))
              if (r.state == UploadRunState.needsFolder) r.runId,
          }
        : const <String>{};
    for (final intent in startable) {
      if (_isClosed()) break;
      if (_cancelRequested(intent.itemUuid)) continue;
      if (waitingForFolder.contains(intent.runId)) continue;
      final runId = intent.runId;
      if (runId != null && _runHeld(runId)) continue;
      if (intent.parentItemUuid != null) continue; // a ZIP child is never PUT
      if (_running.containsKey(intent.itemUuid)) continue;
      if (!intent.bytesOnThisDevice) {
        // Not picked on this device (adopted): never transferred from here.
        await _intents.update(
          bindingToken,
          [intent.itemUuid],
          lastState: Value(UploadItemState.onOtherDevice.wireName),
          onlyIfStateIn: UploadStateGroup.awaitingBytes.states,
        );
        continue;
      }
      final notBefore = _heldNotBefore[intent.itemUuid];
      if (notBefore != null && notBefore > now) {
        if (heldUntil == null || notBefore < heldUntil) heldUntil = notBefore;
        continue;
      }
      final slot = _slotFor(intent.itemUuid, slots);
      if (slot == null) {
        unstarted = true;
        // Not a break: later adopted rows still convert to on_other_device.
        continue;
      }
      _pinnedTo.remove(intent.itemUuid);
      _slotOf[intent.itemUuid] = slot;
      _running[intent.itemUuid] = Completer<void>();
      _transfers[intent.itemUuid] = _runTransfer(bindingToken, intent);
    }
    // A waiting slot is not forgotten while another is free: the pass asks
    // again when the earliest one may send. A held file's wait is not the
    // pass's: its own timer asks for a pass when its time arrives.
    _heldUntilMs = unstarted ? _earliestSlotWait(slots) : null;
    _askHeldAt(heldUntil);
  }

  /// Whether [cause] says the server still holds an earlier transfer of
  /// the file.
  static bool _heldByServer(Object cause) => switch (cause) {
    ApiException(:final errorCode) => errorCode == _transferInProgressCode,
    _TransferStop(disposition: SubmissionAmbiguousAs(:final code)) =>
      code == _transferInProgressCode,
    // The status asked first says `receiving`: the same answer.
    StatusPending() => true,
    _ => false,
  };

  /// [itemUuid] waits on its own, longer with each such answer in a row;
  /// its slot sends the next file.
  void _heldWaits(String itemUuid) {
    final answers = (_heldAnswers[itemUuid] ?? 0) + 1;
    _heldAnswers[itemUuid] = answers;
    final step =
        _heldByServerWaits[answers <= _heldByServerWaits.length
            ? answers - 1
            : _heldByServerWaits.length - 1];
    _heldNotBefore[itemUuid] = _clock.nowUtcMs() + step.inMilliseconds;
  }

  /// Runs detached: whatever happens, the slot is released and a new pass
  /// requested.
  Future<void> _runTransfer(String token, UploadIntentRecord intent) async {
    try {
      await _transfer(token, intent);
    } catch (e, st) {
      if (e is ServerInstanceChangedException) {
        _onInstanceChanged();
      } else if (!_isClosed() &&
          e is! UploadTransferAborted &&
          e is! BindingFencedException &&
          e is! BindingGateClosedException &&
          e is! TokenWithheldException) {
        // Unclassified: this loop waits out the backoff before its next
        // attempt. A withheld token sent nothing: no wait, the next pass
        // tries again.
        _slotWaitsFor(
          intent.itemUuid,
          _transferBackoff.nextDelay(reason: BackoffReason.transient),
        );
      }
      developer.log(
        'upload transfer failed',
        name: 'UploadManager',
        error: e,
        stackTrace: st,
      );
    } finally {
      _running.remove(intent.itemUuid);
      _slotOf.remove(intent.itemUuid);
      // Only drops the entry: the removed future is not waited for.
      unawaited(_transfers.remove(intent.itemUuid));
      _stalled.remove(intent.itemUuid);
      _setProgress(intent.itemUuid, null);
      _requestPass('transferEnded');
    }
  }

  /// Releases every notifier of an item that is not transferring and that no
  /// row listens to; [progressOf] hands a later subscriber a fresh one.
  void _releaseUnusedProgress() {
    _progressOf.removeWhere((itemUuid, notifier) {
      if (_running.containsKey(itemUuid) || notifier.isListened) return false;
      notifier.dispose();
      return true;
    });
  }

  void _setProgress(String itemUuid, int? bytes) {
    final listed = _progress.value.containsKey(itemUuid);
    if (bytes != null) {
      _progressOf.putIfAbsent(itemUuid, _ItemProgress.new).value = bytes;
      if (!listed) _progress.value = {..._progress.value, itemUuid: bytes};
    } else {
      final notifier = _progressOf[itemUuid];
      if (notifier != null) {
        notifier.value = null;
        // A row still listening keeps its notifier; with none listening the
        // transfer's notifier is released, and the next call to [progressOf]
        // hands out a fresh one.
        if (!notifier.isListened) {
          _progressOf.remove(itemUuid);
          notifier.dispose();
        }
      }
      if (listed) {
        _progress.value = {..._progress.value}..remove(itemUuid);
      }
    }
  }

  /// Ends a row whose bytes were refused with [code]: in the state of [ended],
  /// else failed on this device.
  Future<void> _writeRefused(
    String token,
    String itemUuid,
    UploadItem? ended,
    String code,
  ) {
    final startable = UploadStateGroup.awaitingBytes.states;
    return ended == null
        ? _intents.update(
            token,
            [itemUuid],
            lastState: Value(UploadItemState.failed.wireName),
            lastErrorCode: Value(code),
            onlyIfStateIn: startable,
          )
        : _intents.takeServerState(
            token,
            ended,
            code: ended.error?.code ?? code,
            onlyIfStateIn: startable,
          );
  }

  /// What the server says about the item, as a submission status.
  (SubmissionStatus, UploadItem) _statusOf(UploadItem item) {
    final state = item.state;
    final SubmissionStatus status = state == UploadItemState.allocated
        ? const StatusAbsent()
        : state == UploadItemState.receiving
        ? const StatusPending()
        : UploadStateGroup.failedForGood.contains(state)
        ? StatusRejected(item.error?.code ?? item.rawState)
        : StatusAccepted(item.toReceipt());
    return (status, item);
  }

  Future<void> _transfer(String token, UploadIntentRecord intent) async {
    bool cancelled() => _cancelRequested(intent.itemUuid);
    if (cancelled()) return;
    final startable = UploadStateGroup.awaitingBytes.states;
    final operation = intent.transferOperationUuid ?? _newUuid();
    FileUploadSource? opened; // the fresh-item check's source, reused by send
    if (intent.transferOperationUuid == null) {
      // No operation id yet: nothing was ever sent, so there is no lost
      // answer to settle by status and a lost source needs no request.
      Future<void> stop(UploadItemState state) => _intents.update(
        token,
        [intent.itemUuid],
        lastState: Value(state.wireName),
        onlyIfStateIn: startable,
      );
      try {
        opened = await _openChecked(intent);
      } on UploadSourceUnavailable {
        return stop(UploadItemState.needsReselect);
      } on UploadSourceChanged {
        return stop(UploadItemState.sourceChanged);
      }
      // Persist-before-send needs the id; nothing else changes yet.
      await _intents.update(
        token,
        [intent.itemUuid],
        transferOperationUuid: Value(operation),
        onlyIfStateIn: startable,
      );
    }
    await _submissions.prepare(
      kind: uploadContentSubmissionKind,
      operationUuid: operation,
      frozenBodyJson: null,
      bindingToken: token,
    );

    UploadItem? fetched;
    SubmissionStatus? asked; // the status query's answer, for `send` to reuse
    Future<SubmissionStatus> status() async {
      final (answer, item) = _statusOf(
        await _api.getItem(intent.itemUuid, abortTrigger: _closing),
      );
      fetched = item;
      return answer;
    }

    final outcome = await _submissions.submit(
      operation,
      status: (_) async => asked = await status(),
      send: (request) async {
        final answer = asked ?? await status();
        asked = null;
        switch (answer) {
          case StatusAbsent():
            fetched = null; // the PUT's answer makes this stale
            // The source is opened only now: a file the server already
            // holds settles by status even when the local file is gone.
            // _openChecked throws UploadSourceUnavailable for a descriptor
            // that cannot be read, so the `!` below is safe.
            final source = opened ?? await _openChecked(intent);
            final descriptor = intent.descriptor!;
            await _intents.update(
              token,
              [intent.itemUuid],
              lastState: Value(UploadItemState.transferring.wireName),
              lastErrorCode: const Value(null),
              onlyIfStateIn: startable,
            );
            final abort = _running[intent.itemUuid]!;
            var lastProgressMs = _clock.nowUtcMs();
            Timer? watchdog;
            Timer? answerTimer;
            var allSent = false;
            void arm() {
              if (allSent) return;
              watchdog = _timer(UploadManager.stallCheckInterval, () {
                if (_clock.nowUtcMs() - lastProgressMs <
                    UploadManager.stallTimeout.inMilliseconds) {
                  return arm();
                }
                _stalled.add(intent.itemUuid);
                if (!abort.isCompleted) abort.complete();
              });
            }

            arm();
            try {
              final item = await _api.putContent(
                intent.itemUuid,
                source,
                expectedLength: descriptor.length,
                expectedSha256: descriptor.sha256,
                onProgress: (n) {
                  lastProgressMs = _clock.nowUtcMs();
                  _setProgress(intent.itemUuid, n);
                  if (n >= descriptor.length && !allSent) {
                    // Every byte is out: the server now stores the file, and
                    // no progress can come. Only the answer timeout bounds it.
                    allSent = true;
                    watchdog?.cancel();
                    answerTimer = _timer(UploadManager.answerTimeout, () {
                      _stalled.add(intent.itemUuid);
                      if (!abort.isCompleted) abort.complete();
                    });
                  }
                },
                abortTrigger: Future.any([request.abortSignal, abort.future]),
              );
              return item.toReceipt();
            } finally {
              watchdog?.cancel();
              answerTimer?.cancel();
            }
          case StatusAccepted(:final receipt):
            return receipt;
          case StatusRejected(:final code):
            throw _TransferStop(SubmissionTerminal(code));
          case StatusPending():
            throw const _TransferStop(
              SubmissionAmbiguousAs(_transferInProgressCode),
            );
        }
      },
      onFailure: (e) => switch (e) {
        _TransferStop(:final disposition) => disposition,
        ServerInstanceChangedException() => _instanceChangedDuringTransfer(),
        UploadTransferAborted() when _instanceChanged() =>
          const LeaveSubmissionUntouched(),
        UploadTransferAborted() when !_isClosed() => SubmissionAmbiguousAs(
          _stalled.contains(intent.itemUuid) ? 'stalled' : 'aborted',
        ),
        // A refusal of access is the admin's to fix: final, never resent.
        ApiException(errorCode: libraryPermissionDeniedCode) =>
          const SubmissionTerminal(libraryPermissionDeniedCode),
        UploadSourceChanged() => const SubmissionTerminal('source_changed'),
        UploadSourceUnavailable() => const SubmissionTerminal(
          'source_unavailable',
        ),
        _ => UploadManager.commonFailure(e),
      },
    );
    // A cancelled item's row belongs to the cancel; an aborted send is no
    // failure to pace.
    if (cancelled()) return;
    if (outcome is! SubmissionAmbiguous || !_heldByServer(outcome.cause)) {
      _heldAnswers.remove(intent.itemUuid);
      _heldNotBefore.remove(intent.itemUuid);
    }
    switch (outcome) {
      case SubmissionAccepted(:final receipt):
        await _intents.update(
          token,
          [intent.itemUuid],
          lastState: Value(receipt['state'] as String),
          lastErrorCode: const Value(null),
          onlyIfStateIn: startable,
        );
        _transferBackoff.reset();
      case SubmissionRejected(code: 'source_changed' || 'source_unavailable'):
        // Local and final for this operation; only a reselect resends.
        final changed = outcome.code == 'source_changed';
        await _intents.update(
          token,
          [intent.itemUuid],
          lastState: Value(
            changed
                ? UploadItemState.sourceChanged.wireName
                : UploadItemState.needsReselect.wireName,
          ),
          lastErrorCode: Value(outcome.code),
          onlyIfStateIn: startable,
        );
      case SubmissionRejected(:final code):
        UploadItem? item = fetched;
        if (item == null) {
          try {
            item = await _api.getItem(intent.itemUuid, abortTrigger: _closing);
          } on ApiException {
            item = null; // a failed lookup still ends the item: no loop
          } on NetworkException {
            item = null;
          } on TimeoutException {
            item = null;
          }
        }
        // A refusal that leaves the item dispatchable ends in a local
        // failure; the same item is never sent again.
        final dispatchable =
            item == null ||
            UploadStateGroup.awaitingOrReceivingBytes.contains(item.state);
        await _writeRefused(
          token,
          intent.itemUuid,
          dispatchable ? null : item,
          code,
        );
        // A 413 at the content request leaves the item `allocated` on the
        // server: the app cancels it once, so its bytes stop counting as
        // queued. The cancel's answer changes nothing in the row, and its
        // failure is not retried. Only the limit's 413 joins the run's
        // not-sent count; a file refused for its size is a failed file.
        if (dispatchable &&
            (code == storageLimitExceededCode ||
                code == uploadTooLargeCode ||
                code == libraryPermissionDeniedCode)) {
          await _runs.countRefused(token, intent.runId, code, 1);
          try {
            await _api.cancelItem(intent.itemUuid, abortTrigger: _closing);
          } on ApiException {
            // ignored: no retry, the row is already final
          } on NetworkException {
            // ignored
          } on TimeoutException {
            // ignored
          } on TokenWithheldException {
            // ignored
          } on UploadTransferAborted {
            // ignored
          }
        }
      case SubmissionAmbiguous(:final cause):
        // The status of a send that was cut says the server forgot the
        // upload: the row ends as expired, as a forgotten batch does, and
        // is not asked about again. Only the server's own codes end it: a
        // 404 from anything else (a proxy) stays an unanswered status.
        if (cause is ApiException &&
            cause.statusCode == 404 &&
            (cause.errorCode == 'upload_item_not_found' ||
                cause.errorCode == batchForgottenCode)) {
          await _intents.expireForgotten(token, [
            intent.itemUuid,
          ], onlyIfStateIn: startable);
          return;
        }
        if (isUnauthorized(cause)) {
          // The send was cut by the expired session: no byte moves until the
          // sign-in is back, so the row says it was interrupted, as a cut
          // send does below. The park comes first: a failing row write must
          // not leave the manager sending.
          _onAuthParked(); // a wait for auth, never a failure
          await _intents.update(
            token,
            [intent.itemUuid],
            lastState: Value(UploadItemState.allocated.wireName),
            lastErrorCode: const Value('upload_interrupted'),
            onlyIfStateIn: const {UploadItemState.transferring},
          );
          return;
        }
        // The server leaves the item `allocated` after these answers.
        if (cause is ApiException &&
            cause.errorCode != _transferInProgressCode &&
            (cause.retryable == true ||
                cause.statusCode >= 500 ||
                cause.statusCode == 408)) {
          await _intents.update(
            token,
            [intent.itemUuid],
            lastState: Value(UploadItemState.allocated.wireName),
            lastErrorCode: Value(cause.errorCode),
            onlyIfStateIn: startable,
          );
        } else if (cause is NetworkException ||
            (cause is UploadTransferAborted &&
                _stalled.contains(intent.itemUuid))) {
          // A cut or stalled send: no byte moves while the backoff runs, so
          // a row that was sending says it was interrupted (the next send
          // asks the status first, under the same operation id).
          await _intents.update(
            token,
            [intent.itemUuid],
            lastState: Value(UploadItemState.allocated.wireName),
            lastErrorCode: const Value('upload_interrupted'),
            onlyIfStateIn: const {UploadItemState.transferring},
          );
        }
        // The server still holds an earlier transfer: no slot waits for it.
        if (_heldByServer(cause)) {
          _heldWaits(intent.itemUuid);
          return;
        }
        // A refusal that names its own wait waits exactly that, so one
        // loop's refusals never lengthen another loop's wait; the shared
        // steps are for failures without a server wait.
        if (cause is ApiException && cause.retryAfter != null) {
          _slotWaitsFor(intent.itemUuid, cause.retryAfter!);
          return;
        }
        final delay = _transferBackoff.nextDelay(
          reason: BackoffReason.transient,
        );
        _slotWaitsFor(intent.itemUuid, delay);
      case SubmissionFenced():
        break;
    }
  }

  /// Opens the item's source and checks its length. Throws
  /// [UploadSourceUnavailable] (also for a lost descriptor) or
  /// [UploadSourceChanged].
  Future<FileUploadSource> _openChecked(UploadIntentRecord intent) async {
    final descriptor = intent.descriptor;
    if (descriptor == null) throw const UploadSourceUnavailable();
    final source = await _openSource(
      descriptor.path,
      displayName: intent.displayName,
    );
    if (source.length != descriptor.length) {
      throw const UploadSourceChanged(SourceChange.length);
    }
    return source;
  }

  SubmissionFailureDisposition _instanceChangedDuringTransfer() {
    _onInstanceChanged();
    return const LeaveSubmissionUntouched();
  }
}

/// A status-first answer that settles the transfer without sending bytes;
/// the failure hook turns it into [disposition].
class _TransferStop implements Exception {
  const _TransferStop(this.disposition);
  final SubmissionFailureDisposition disposition;
}

/// One item's bytes sent. It tells whether a row still listens, which the
/// manager asks when the transfer has ended.
class _ItemProgress extends ValueNotifier<int?> {
  _ItemProgress() : super(null);

  bool get isListened => hasListeners;
}
