import 'dart:async';
import 'dart:convert';

import 'package:collection/collection.dart';
import 'package:drift/drift.dart'
    show
        BooleanExpressionOperators,
        ComparableExpr,
        Constant,
        OrderingTerm,
        Value;
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:frontend/api/api_client.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/database/statement_ids.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/clock.dart';
import 'package:frontend/services/local_resettable.dart';
import 'package:riverpod/riverpod.dart';

/// Submission states: `prepared → sent → accepted | rejected |
/// ambiguous`.
enum SubmissionState { prepared, sent, accepted, rejected, ambiguous }

/// The kinds of the request records that more than one place names; those of
/// the review are `ReviewActionKind`'s.
const trackDeletionSubmissionKind = 'track_deletion';
const uploadAllocationSubmissionKind = 'upload_allocation';
const uploadContentSubmissionKind = 'upload_content';

/// One persisted submission (a `durable_submissions` row).
class SubmissionRecord {
  const SubmissionRecord({
    required this.operationUuid,
    required this.kind,
    required this.localBindingId,
    required this.frozenBodyJson,
    required this.state,
    required this.receiptJson,
    required this.errorCode,
    required this.createdAtMs,
    required this.updatedAtMs,
  });

  final String operationUuid;
  final String kind;
  final String localBindingId;
  final String? frozenBodyJson;
  final SubmissionState state;
  final String? receiptJson;
  final String? errorCode;
  final int createdAtMs;
  final int updatedAtMs;

  /// The server's own sentence for a rejection that was kept with one.
  String? get refusalSentence =>
      state == SubmissionState.rejected ? _sentenceIn(receiptJson) : null;
}

Map<String, dynamic>? _receiptOfRefusal(String? sentence) =>
    sentence == null ? null : {'sentence': sentence};

/// Reads what [_receiptOfRefusal] made.
String? _sentenceIn(String? receiptJson) => receiptJson == null
    ? null
    : (jsonDecode(receiptJson) as Map<String, dynamic>)['sentence'] as String?;

/// [DurableSubmission.prepare] was called again for a stored operation with
/// a different kind or body. The stored (frozen) body is never replaced.
class SubmissionConflict implements Exception {
  SubmissionConflict(this.operationUuid);
  final String operationUuid;

  @override
  String toString() => 'SubmissionConflict($operationUuid)';
}

/// [DurableSubmission.submit] after [DurableSubmission.quiesce].
class SubmissionClosed implements Exception {
  @override
  String toString() => 'SubmissionClosed';
}

/// What the server knows about an operation (the status GET).
sealed class SubmissionStatus {
  const SubmissionStatus();
}

/// The server holds a receipt: the operation was accepted.
final class StatusAccepted extends SubmissionStatus {
  const StatusAccepted(this.receipt);
  final Map<String, dynamic> receipt;
}

/// The server rejected the operation for good.
final class StatusRejected extends SubmissionStatus {
  const StatusRejected(this.code);
  final String code;
}

/// The server has no record of the operation: it never arrived, so the
/// same frozen request may be sent again. Callers return this only for a
/// definite "never saw it" answer, never for a failed lookup.
final class StatusAbsent extends SubmissionStatus {
  const StatusAbsent();
}

/// The server has the operation but it has not settled yet (still receiving
/// or committing): neither resend nor resolve; the operation stays ambiguous.
final class StatusPending extends SubmissionStatus {
  const StatusPending();
}

/// The result of [DurableSubmission.submit].
sealed class SubmissionOutcome {
  const SubmissionOutcome();
}

final class SubmissionAccepted extends SubmissionOutcome {
  const SubmissionAccepted(this.receipt);
  final Map<String, dynamic> receipt;
}

final class SubmissionRejected extends SubmissionOutcome {
  const SubmissionRejected(this.code, {this.sentence});
  final String code;

  /// The server's own sentence for it, when the caller's hook gave one.
  final String? sentence;
}

/// The request may or may not have reached the server; the next submit
/// asks for its status before sending again.
final class SubmissionAmbiguous extends SubmissionOutcome {
  const SubmissionAmbiguous(this.cause);
  final Object cause;
}

/// The binding the operation was created under is gone (reset, logout,
/// user switch, another server). Gone before anything went out: nothing was
/// sent or recorded. Gone while a request was out (the send, or the status
/// query of an earlier attempt): that request may have reached the server,
/// and a send may have been accepted, but its answer was not recorded; the
/// row, which belongs to the gone binding, stays as last written (`sent`
/// after a send).
final class SubmissionFenced extends SubmissionOutcome {
  const SubmissionFenced();
}

/// What a send callback gets: the frozen body exactly as stored, and a
/// signal that completes when the helper is quiesced (abort the request).
class SubmissionRequest {
  const SubmissionRequest({
    required this.operationUuid,
    required this.frozenBodyJson,
    required this.abortSignal,
  });

  final String operationUuid;
  final String? frozenBodyJson;
  final Future<void> abortSignal;
}

/// What a caller's [SubmissionFailureHook] wants done with a failed send or
/// status query.
sealed class SubmissionFailureDisposition {
  const SubmissionFailureDisposition();
}

/// The row ends exactly as it was before the `submit` call, and the original
/// error is rethrown.
final class LeaveSubmissionUntouched extends SubmissionFailureDisposition {
  const LeaveSubmissionUntouched();
}

/// The row becomes `rejected` with [code] and the server's own [sentence];
/// the outcome is [SubmissionRejected].
final class SubmissionTerminal extends SubmissionFailureDisposition {
  const SubmissionTerminal(this.code, {this.sentence});
  final String code;
  final String? sentence;
}

/// The row becomes `ambiguous` with [code]; the outcome is
/// [SubmissionAmbiguous].
final class SubmissionAmbiguousAs extends SubmissionFailureDisposition {
  const SubmissionAmbiguousAs(this.code);
  final String code;
}

/// Asked first about every failure of a send or status query. Null falls
/// through to the built-in classification.
typedef SubmissionFailureHook =
    SubmissionFailureDisposition? Function(Object error);

typedef SubmissionSend =
    Future<Map<String, dynamic>> Function(SubmissionRequest request);

/// Asks the server what it knows about an operation. The caller maps "the
/// server never saw this operation" (e.g. a 404 receipt lookup) to
/// [StatusAbsent]; a thrown error keeps the operation ambiguous and unsent.
typedef SubmissionStatusQuery =
    Future<SubmissionStatus> Function(String operationUuid);

class DurableSubmission implements Quiescable {
  DurableSubmission({
    required AppDatabase db,
    required ServerBindingRepository binding,
    required Clock clock,
  }) : _db = db,
       _binding = binding,
       _clock = clock;

  final AppDatabase _db;
  final ServerBindingRepository _binding;
  final Clock _clock;

  static SubmissionRecord _toRecord(DurableSubmissionRow r) => SubmissionRecord(
    operationUuid: r.operationUuid,
    kind: r.kind,
    localBindingId: r.localBindingId,
    frozenBodyJson: r.frozenBodyJson,
    state: SubmissionState.values.byName(r.state),
    receiptJson: r.receiptJson,
    errorCode: r.errorCode,
    createdAtMs: r.createdAt,
    updatedAtMs: r.updatedAt,
  );

  Future<DurableSubmissionRow?> _row(String operationUuid) => (_db.select(
    _db.durableSubmissions,
  )..where((t) => t.operationUuid.equals(operationUuid))).getSingleOrNull();

  /// Persists a `prepared` row before anything is sent. Idempotent for the
  /// same kind and body; a different kind or body throws
  /// [SubmissionConflict] and never replaces the stored row.
  Future<SubmissionRecord> prepare({
    required String kind,
    required String operationUuid,
    required String? frozenBodyJson,
    required String bindingToken,
  }) {
    if (_closed) return Future.error(SubmissionClosed());
    return _binding.runFenced(bindingToken, () async {
      final existing = await _row(operationUuid);
      if (existing != null) {
        if (existing.localBindingId == bindingToken &&
            existing.kind == kind &&
            existing.frozenBodyJson == frozenBodyJson) {
          return _toRecord(existing);
        }
        throw SubmissionConflict(operationUuid);
      }
      final now = _clock.nowUtcMs();
      await _db
          .into(_db.durableSubmissions)
          .insert(
            DurableSubmissionsCompanion.insert(
              operationUuid: operationUuid,
              kind: kind,
              localBindingId: bindingToken,
              frozenBodyJson: Value(frozenBodyJson),
              state: SubmissionState.prepared.name,
              createdAt: now,
              updatedAt: now,
            ),
          );
      return _toRecord((await _row(operationUuid))!);
    });
  }

  Future<SubmissionRecord?> find(String operationUuid) async {
    final row = await _row(operationUuid);
    return row == null ? null : _toRecord(row);
  }

  final Map<String, Future<SubmissionOutcome>> _inFlight = {};
  final Completer<void> _abort = Completer<void>();
  bool _closed = false;

  /// One signal per running send and status read, completed by [quiesce]
  /// and dropped when its call ends: a finished call leaves no listener on
  /// a future that lives until sign-out.
  final Set<Completer<void>> _openAborts = {};

  /// How many sends and status reads hold an abort signal now.
  @visibleForTesting
  int get openAbortSignals => _openAborts.length;

  /// A new abort signal for one call; already completed after a quiesce.
  Completer<void> _openAbort() {
    final abort = Completer<void>();
    if (_closed) {
      abort.complete();
    } else {
      _openAborts.add(abort);
    }
    return abort;
  }

  /// Sends the stored frozen request, recovering status-first when an earlier
  /// attempt may have reached the server (`sent` or `ambiguous`).
  ///
  /// A submit of an operation already in flight returns that same future (no
  /// second send or status query). A binding change (the fence) before or
  /// during the call yields [SubmissionFenced], and nothing more is written
  /// to the row: a request already out (the send, or an earlier attempt's
  /// status query) may have reached the server, and the row stays as last
  /// written (`sent` after a send).
  Future<SubmissionOutcome> submit(
    String operationUuid, {
    required SubmissionSend send,
    required SubmissionStatusQuery status,
    SubmissionFailureHook? onFailure,
  }) {
    if (_closed) return Future.error(SubmissionClosed());
    final running = _inFlight[operationUuid];
    if (running != null) return running;
    final future = _submitFenced(
      operationUuid,
      send: send,
      status: status,
      onFailure: onFailure,
    );
    _inFlight[operationUuid] = future;
    // Block bodies: `remove` returns the (possibly failed) future itself,
    // which the derived future would adopt as an unhandled error.
    unawaited(
      future.then<void>(
        (_) {
          unawaited(_inFlight.remove(operationUuid));
        },
        onError: (Object _) {
          unawaited(_inFlight.remove(operationUuid));
        },
      ),
    );
    return future;
  }

  Future<SubmissionOutcome> _submitFenced(
    String operationUuid, {
    required SubmissionSend send,
    required SubmissionStatusQuery status,
    SubmissionFailureHook? onFailure,
  }) async {
    try {
      return await _submit(
        operationUuid,
        send: send,
        status: status,
        onFailure: onFailure,
      );
    } on BindingFencedException {
      return const SubmissionFenced();
    }
  }

  Future<SubmissionOutcome> _submit(
    String operationUuid, {
    required SubmissionSend send,
    required SubmissionStatusQuery status,
    SubmissionFailureHook? onFailure,
  }) async {
    final row = await _row(operationUuid);
    if (row == null) throw StateError('No submission $operationUuid');
    final state = SubmissionState.values.byName(row.state);

    switch (state) {
      case SubmissionState.accepted:
        return SubmissionAccepted(
          jsonDecode(row.receiptJson!) as Map<String, dynamic>,
        );
      case SubmissionState.rejected:
        return SubmissionRejected(
          row.errorCode ?? 'rejected',
          sentence: _sentenceIn(row.receiptJson),
        );
      case SubmissionState.sent || SubmissionState.ambiguous:
        final resolved = await _resolveByStatus(row, status, onFailure);
        if (resolved != null) return resolved;
      case SubmissionState.prepared:
        break;
    }

    // Quiesce may have started while this submit was reading or querying:
    // only new sends are refused; the row stays as it is.
    if (_closed) throw SubmissionClosed();
    await _write(row, state: SubmissionState.sent);
    Map<String, dynamic>? receipt;
    Object? failure;
    StackTrace? failureTrace;
    final abort = _openAbort();
    try {
      receipt = await send(
        SubmissionRequest(
          operationUuid: operationUuid,
          frozenBodyJson: row.frozenBodyJson,
          abortSignal: abort.future,
        ),
      );
    } catch (e, st) {
      failure = e;
      failureTrace = st;
    } finally {
      _openAborts.remove(abort);
    }
    if (failure != null) {
      return _settleFailure(
        row,
        failure,
        failureTrace!,
        onFailure,
        canReject: true,
        restoreRow: true,
      );
    }
    await _write(row, state: SubmissionState.accepted, receipt: receipt);
    return SubmissionAccepted(receipt!);
  }

  /// Asks the server what it knows. Returns the final outcome, or null when
  /// the server never saw the operation (the caller sends it again).
  Future<SubmissionOutcome?> _resolveByStatus(
    DurableSubmissionRow row,
    SubmissionStatusQuery status,
    SubmissionFailureHook? onFailure,
  ) async {
    // The status GET would go out under the current session: check the
    // row's binding first (throws BindingFencedException when it is gone).
    await _binding.runFenced(row.localBindingId, () async {});
    if (_closed) throw SubmissionClosed(); // quiesced: ask nothing
    SubmissionStatus? answer;
    Object? failure;
    StackTrace? failureTrace;
    final abort = _openAbort();
    try {
      // A quiesce (sign-out, reset) stops the wait: a status read that hangs
      // must not hold it. The row stays as it is, and nothing is sent.
      answer = await Future.any([
        status(row.operationUuid),
        abort.future.then<SubmissionStatus>((_) => throw SubmissionClosed()),
      ]);
    } on SubmissionClosed {
      rethrow;
    } catch (e, st) {
      failure = e;
      failureTrace = st;
    } finally {
      _openAborts.remove(abort);
    }
    if (failure != null) {
      // A failed status query never proves a rejection.
      return _settleFailure(
        row,
        failure,
        failureTrace!,
        onFailure,
        canReject: false,
      );
    }
    switch (answer!) {
      case StatusAccepted(:final receipt):
        await _write(row, state: SubmissionState.accepted, receipt: receipt);
        return SubmissionAccepted(receipt);
      case StatusRejected(:final code):
        await _write(row, state: SubmissionState.rejected, errorCode: code);
        return SubmissionRejected(code);
      case StatusAbsent():
        return null;
      case StatusPending():
        return const SubmissionAmbiguous(StatusPending());
    }
  }

  /// Records a failed send or status query. The caller's [onFailure] hook is
  /// asked first; otherwise an unclassified error is written as ambiguous
  /// 'unexpected' and rethrown. [restoreRow] is true when the send path had
  /// already written `sent`, which [LeaveSubmissionUntouched] puts back.
  Future<SubmissionOutcome> _settleFailure(
    DurableSubmissionRow row,
    Object error,
    StackTrace trace,
    SubmissionFailureHook? onFailure, {
    required bool canReject,
    bool restoreRow = false,
  }) async {
    switch (onFailure?.call(error)) {
      case LeaveSubmissionUntouched():
        if (restoreRow) {
          await _binding.runFenced(row.localBindingId, () async {
            await (_db.update(
              _db.durableSubmissions,
            )..where((t) => t.operationUuid.equals(row.operationUuid))).write(
              DurableSubmissionsCompanion(
                state: Value(row.state),
                errorCode: Value(row.errorCode),
                receiptJson: Value(row.receiptJson),
                updatedAt: Value(row.updatedAt),
              ),
            );
          });
        }
        Error.throwWithStackTrace(error, trace);
      case SubmissionTerminal(:final code, :final sentence):
        await _write(
          row,
          state: SubmissionState.rejected,
          receipt: _receiptOfRefusal(sentence),
          errorCode: code,
        );
        return SubmissionRejected(code, sentence: sentence);
      case SubmissionAmbiguousAs(:final code):
        await _write(row, state: SubmissionState.ambiguous, errorCode: code);
        return SubmissionAmbiguous(error);
      case null:
        break;
    }
    final classified = _classify(error);
    if (classified == null) {
      await _write(
        row,
        state: SubmissionState.ambiguous,
        errorCode: 'unexpected',
      );
      Error.throwWithStackTrace(error, trace);
    }
    final (state, code) = classified;
    if (state == SubmissionState.rejected && canReject) {
      await _write(row, state: state, errorCode: code);
      return SubmissionRejected(code);
    }
    await _write(row, state: SubmissionState.ambiguous, errorCode: code);
    return SubmissionAmbiguous(error);
  }

  /// `(rejected | ambiguous, code)` for transport and API errors; null for
  /// anything else. Only the code is kept, never the exception message.
  static (SubmissionState, String)? _classify(Object error) {
    if (error is ApiException) {
      final code = error.errorCode ?? 'http_${error.statusCode}';
      return (
        error.isDefinitiveRefusal
            ? SubmissionState.rejected
            : SubmissionState.ambiguous,
        code,
      );
    }
    if (error is NetworkException || error is TimeoutException) {
      return (SubmissionState.ambiguous, 'network');
    }
    return null;
  }

  /// One fenced transition. Receipt and error code are replaced, so an
  /// accepted row ends with a NULL error code.
  Future<void> _write(
    DurableSubmissionRow row, {
    required SubmissionState state,
    Map<String, dynamic>? receipt,
    String? errorCode,
  }) => _binding.runFenced(row.localBindingId, () async {
    await (_db.update(
      _db.durableSubmissions,
    )..where((t) => t.operationUuid.equals(row.operationUuid))).write(
      DurableSubmissionsCompanion(
        state: Value(state.name),
        receiptJson: receipt == null
            ? const Value.absent()
            : Value(jsonEncode(receipt)),
        errorCode: Value(errorCode),
        updatedAt: Value(_clock.nowUtcMs()),
      ),
    );
  });

  /// Settles a record not yet accepted or rejected as rejected with [code],
  /// without sending it: its caller replaced the operation with another.
  /// A finished or missing record is left as it is.
  Future<void> abandon(String operationUuid, {required String code}) async {
    if (_closed) throw SubmissionClosed();
    final row = await _row(operationUuid);
    if (row == null) return;
    final state = SubmissionState.values.byName(row.state);
    if (state == SubmissionState.accepted ||
        state == SubmissionState.rejected) {
      return;
    }
    await _write(row, state: SubmissionState.rejected, errorCode: code);
  }

  /// Rows of [bindingToken] that are not yet accepted or rejected, oldest
  /// first. Read-only.
  Future<List<SubmissionRecord>> unresolved({
    required String bindingToken,
    String? kind,
  }) async {
    final query = _db.select(_db.durableSubmissions)
      ..where(
        (t) =>
            t.localBindingId.equals(bindingToken) &
            t.state.isIn([
              SubmissionState.prepared.name,
              SubmissionState.sent.name,
              SubmissionState.ambiguous.name,
            ]) &
            (kind == null ? const Constant(true) : t.kind.equals(kind)),
      )
      ..orderBy([
        (t) => OrderingTerm.asc(t.createdAt),
        (t) => OrderingTerm.asc(t.operationUuid),
      ]);
    return [for (final r in await query.get()) _toRecord(r)];
  }

  /// The accepted and rejected records of [bindingToken] and [kind] whose end
  /// is not dealt with ([markEndDealtWith]), oldest first. Read-only.
  Future<List<SubmissionRecord>> endsNotDealtWith({
    required String bindingToken,
    required String kind,
  }) async {
    final query = _db.select(_db.durableSubmissions)
      ..where(
        (t) =>
            t.localBindingId.equals(bindingToken) &
            t.kind.equals(kind) &
            t.state.isIn([
              SubmissionState.accepted.name,
              SubmissionState.rejected.name,
            ]) &
            t.endDealtWith.equals(false),
      )
      ..orderBy([
        (t) => OrderingTerm.asc(t.createdAt),
        (t) => OrderingTerm.asc(t.operationUuid),
      ]);
    return [for (final r in await query.get()) _toRecord(r)];
  }

  /// Replaces the receipt of an accepted record with a later one of the
  /// server. Does nothing without such a record.
  Future<void> keepReceipt(
    String operationUuid,
    Map<String, dynamic> receipt,
  ) => _writeFinished(
    operationUuid,
    const {SubmissionState.accepted},
    DurableSubmissionsCompanion(receiptJson: Value(jsonEncode(receipt))),
  );

  /// The end of an accepted or rejected record needs nothing more:
  /// [endsNotDealtWith] leaves it out. Does nothing without such a record.
  Future<void> markEndDealtWith(String operationUuid) => _writeFinished(
    operationUuid,
    const {SubmissionState.accepted, SubmissionState.rejected},
    const DurableSubmissionsCompanion(endDealtWith: Value(true)),
  );

  /// One fenced write that leaves `updated_at` as the time of the end.
  Future<void> _writeFinished(
    String operationUuid,
    Set<SubmissionState> states,
    DurableSubmissionsCompanion values,
  ) async {
    final row = await _row(operationUuid);
    if (row == null || !states.any((s) => s.name == row.state)) return;
    await _binding.runFenced(row.localBindingId, () async {
      await (_db.update(
        _db.durableSubmissions,
      )..where((t) => t.operationUuid.equals(operationUuid))).write(values);
    });
  }

  /// Deletes the finished (accepted or rejected) records of [bindingToken]
  /// of the given [kinds] whose `updated_at` is before [updatedBeforeMs] and
  /// for which [keep] is false, in one fenced transaction. A record not yet
  /// sent or not yet answered is never deleted, at any age. Never every kind
  /// at once: deletion jobs keep their records here too. Returns how many
  /// were deleted.
  Future<int> pruneOlderThan({
    required String bindingToken,
    required Set<String> kinds,
    required int updatedBeforeMs,
    required bool Function(String operationUuid) keep,
  }) {
    if (kinds.isEmpty) return Future.value(0);
    return _binding.runFenced(bindingToken, () async {
      final old =
          await (_db.selectOnly(_db.durableSubmissions)
                ..addColumns([_db.durableSubmissions.operationUuid])
                ..where(
                  _db.durableSubmissions.localBindingId.equals(bindingToken) &
                      _db.durableSubmissions.kind.isIn(kinds) &
                      _db.durableSubmissions.state.isIn([
                        SubmissionState.accepted.name,
                        SubmissionState.rejected.name,
                      ]) &
                      _db.durableSubmissions.updatedAt.isSmallerThanValue(
                        updatedBeforeMs,
                      ),
                ))
              .map((r) => r.read(_db.durableSubmissions.operationUuid)!)
              .get();
      final going = [
        for (final uuid in old)
          if (!keep(uuid)) uuid,
      ];
      var deleted = 0;
      for (final chunk in going.slices(idsPerStatement)) {
        deleted +=
            await (_db.delete(_db.durableSubmissions)..where(
                  (t) =>
                      t.localBindingId.equals(bindingToken) &
                      t.operationUuid.isIn(chunk),
                ))
                .go();
      }
      return deleted;
    });
  }

  /// Unanswered rows of every binding, for counting what a log-out kept.
  /// Read-only.
  Future<List<SubmissionRecord>> unresolvedAll({String? kind}) async {
    final query = _db.select(_db.durableSubmissions)
      ..where(
        (t) =>
            t.state.isIn([
              SubmissionState.prepared.name,
              SubmissionState.sent.name,
              SubmissionState.ambiguous.name,
            ]) &
            (kind == null ? const Constant(true) : t.kind.equals(kind)),
      );
    return [for (final r in await query.get()) _toRecord(r)];
  }

  @override
  String get quiesceName => 'submissions';

  /// Reset quiesce: closes admission, aborts every send in flight, stops
  /// waiting for every status query in flight (that submit throws
  /// [SubmissionClosed]) and waits for the submits to settle. Idempotent.
  @override
  Future<void> quiesce() async {
    _closed = true;
    if (!_abort.isCompleted) _abort.complete();
    for (final abort in _openAborts.toList()) {
      if (!abort.isCompleted) abort.complete();
    }
    for (final running in _inFlight.values.toList()) {
      try {
        await running;
      } catch (_) {}
    }
  }
}

/// The submission helper for this scope. Quiesced when the scope is
/// disposed and by a reset.
final durableSubmissionProvider = Provider<DurableSubmission>((ref) {
  final submission = DurableSubmission(
    db: ref.read(databaseProvider),
    binding: ref.read(serverBindingRepositoryProvider),
    clock: ref.read(clockProvider),
  );
  ref.onDispose(submission.quiesce);
  return submission;
});
