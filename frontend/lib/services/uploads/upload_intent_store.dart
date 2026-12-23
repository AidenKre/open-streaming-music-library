// The local upload intents: batch, item and operation UUIDs, the source
// descriptor, expected digest and length, the last state and error, and the
// local_binding_id. Every write asserts the binding inside its transaction
// (a late write after a reset is a no-op), and every read is for one
// binding, so rows left by an earlier sign-in are never sent.
import 'dart:math' show min;

import 'package:drift/drift.dart'
    show
        BaseAggregate,
        BooleanExpressionOperators,
        ComparableExpr,
        Constant,
        CustomExpression,
        Expression,
        InsertMode,
        OrderingTerm,
        QueryRow,
        ResultSetImplementation,
        Selectable,
        SimpleSelectStatement,
        Value,
        Variable;
import 'package:flutter/foundation.dart' show listEquals, visibleForTesting;
import 'package:frontend/database/database.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/models/library_permission_text.dart';
import 'package:frontend/models/upload_filter.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/clock.dart';
import 'package:frontend/services/operations/durable_submission.dart';
import 'package:frontend/services/uploads/throttled_rows.dart';
import 'package:frontend/services/uploads/upload_digest_cache.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:frontend/services/uploads/upload_review_transport.dart';
import 'package:frontend/services/uploads/upload_source.dart';

/// The refusal of a content request that leaves a file `failed` because the
/// owner's limit is reached; its row is one of the run's not-sent files.
const storageLimitExceededCode = 'storage_limit_exceeded';

/// The refusal of a file larger than its allocation.
const uploadTooLargeCode = 'upload_too_large';

/// How long the records of an ended upload are kept: the server's own
/// period (`UPLOAD_RETENTION_S`). Age is each row's `updated_at`.
const uploadRetention = Duration(days: 30);

class NewUploadIntent {
  const NewUploadIntent({
    required this.itemUuid,
    required this.batchUuid,
    required this.selectionIndex,
    required this.displayName,
    required this.descriptor,
    this.runId,
  });
  final String itemUuid;
  final String batchUuid;
  final int selectionIndex;
  final String displayName;
  final UploadSourceDescriptor descriptor;

  /// The run the intent belongs to; null = none.
  final String? runId;
}

class UploadIntentRecord {
  const UploadIntentRecord({
    required this.itemUuid,
    required this.batchUuid,
    required this.parentItemUuid,
    required this.selectionIndex,
    required this.displayName,
    required this.lastState,
    required this.lastErrorCode,
    required this.operationUuid,
    required this.transferOperationUuid,
    required this.reviewGeneration,
    required this.draftJson,
    required this.localBindingId,
    required this.createdAtMs,
    required this.updatedAtMs,
    required this.expectedLength,
    required this.expectedSha256,
    required this.descriptor,
    required this.runId,
    required this.sourcePath,
    this.lastErrorRetryable,
  });

  final String itemUuid;
  final String batchUuid;
  final String? parentItemUuid;
  final int selectionIndex;
  final String displayName;
  final String lastState;
  final String? lastErrorCode;
  final String? operationUuid;
  final String? transferOperationUuid;
  final int? reviewGeneration;
  final String? draftJson;
  final String localBindingId;
  final int createdAtMs;
  final int updatedAtMs;

  /// The allocated digest and length (kept when the source location is
  /// gone); null = unknown.
  final int? expectedLength;
  final String? expectedSha256;

  /// The server's busy answer: the file waits for a slot, which the page
  /// shows as "Waiting for the server", never as an error.
  static const slotsBusyCode = 'upload_slots_busy';

  /// The bytes are on this device: a top-level row picked here (every local
  /// pick stores its digest; an adopted row never has one).
  bool get bytesOnThisDevice =>
      parentItemUuid == null && expectedSha256 != null;

  bool get waitingForServer =>
      lastState == UploadIntentState.allocated &&
      lastErrorCode == slotsBusyCode;

  /// Null when the source must be selected again.
  final UploadSourceDescriptor? descriptor;

  /// The run this intent belongs to; null for an item adopted from the
  /// server's list.
  final String? runId;

  /// The picked file's path, local only; null for an adopted item.
  final String? sourcePath;

  /// The server's per-item `retryable` flag of a failed item; null =
  /// unknown, and always null for an item that is not failed.
  final bool? lastErrorRetryable;

  static UploadIntentRecord _fromRow(UploadIntent r) => UploadIntentRecord(
    itemUuid: r.itemUuid,
    batchUuid: r.batchUuid,
    parentItemUuid: r.parentItemUuid,
    selectionIndex: r.selectionIndex,
    displayName: r.displayName,
    lastState: r.lastState,
    lastErrorCode: r.lastErrorCode,
    operationUuid: r.operationUuid,
    transferOperationUuid: r.transferOperationUuid,
    reviewGeneration: r.reviewGeneration,
    draftJson: r.draftJson,
    localBindingId: r.localBindingId,
    createdAtMs: r.createdAt,
    updatedAtMs: r.updatedAt,
    expectedLength: r.expectedLength,
    expectedSha256: r.expectedSha256,
    descriptor: UploadSourceDescriptor.fromColumns(
      sourcePath: r.sourcePath,
      sourceMtimeMs: r.sourceMtimeMs,
      expectedLength: r.expectedLength,
      expectedSha256: r.expectedSha256,
    ),
    runId: r.runId,
    sourcePath: r.sourcePath,
    lastErrorRetryable: r.lastErrorRetryable,
  );
}

/// The most item ids one statement binds: the SQLite the app ships allows
/// 32,766 variables in one statement, and a run may hold more files.
const _idsPerStatement = 500;

/// [ids] in consecutive parts of at most [_idsPerStatement].
Iterable<List<String>> _chunked(List<String> ids) sync* {
  for (var start = 0; start < ids.length; start += _idsPerStatement) {
    yield ids.sublist(start, min(start + _idsPerStatement, ids.length));
  }
}

class UploadIntentStore {
  UploadIntentStore({
    required AppDatabase db,
    required ServerBindingRepository binding,
    required Clock clock,
    Future<List<String>> Function()? keptTokens,
  }) : _db = db,
       _binding = binding,
       _clock = clock,
       _keptTokens = keptTokens ?? _noKeptTokens;

  static Future<List<String>> _noKeptTokens() async => const [];

  final AppDatabase _db;
  final ServerBindingRepository _binding;
  final Clock _clock;

  /// The tokens whose rows a log-out kept for the same user's take-over
  /// (`DeadSignInRecords.keptTokens`).
  final Future<List<String>> Function() _keptTokens;

  /// Inserts the rows in one fenced transaction.
  Future<void> insertAll(
    String bindingToken,
    List<NewUploadIntent> intents, {
    required String state,
  }) => _binding.runFenced(bindingToken, () async {
    final now = _clock.nowUtcMs();
    for (final i in intents) {
      await _db
          .into(_db.uploadIntents)
          .insert(
            UploadIntentsCompanion.insert(
              itemUuid: i.itemUuid,
              batchUuid: i.batchUuid,
              selectionIndex: i.selectionIndex,
              displayName: i.displayName,
              sourcePath: Value(i.descriptor.path),
              sourceMtimeMs: Value(i.descriptor.mtimeMs),
              runId: Value(i.runId),
              expectedSha256: Value(i.descriptor.sha256),
              expectedLength: Value(i.descriptor.length),
              lastState: state,
              localBindingId: bindingToken,
              createdAt: now,
              updatedAt: now,
            ),
          );
    }
  });

  /// Which of [itemUuids] this binding has a row for, in any state: primary
  /// key reads in chunks, never the whole sign-in.
  Future<Set<String>> _knownAmong(
    String bindingToken,
    Set<String> itemUuids,
  ) async {
    final ids = itemUuids.toList();
    final known = <String>{};
    for (final chunk in _chunked(ids)) {
      final rows =
          await (_db.select(_db.uploadIntents)..where(
                (t) =>
                    t.localBindingId.equals(bindingToken) &
                    t.itemUuid.isIn(chunk),
              ))
              .get();
      known.addAll(rows.map((r) => r.itemUuid));
    }
    return known;
  }

  /// Adopts the listed items that are ZIP children of a local intent of this
  /// binding and have no intent yet. Anything else listed is ignored.
  Future<void> adoptListedChildren(
    String bindingToken,
    List<UploadItem> listed,
  ) async {
    final known = await _knownAmong(bindingToken, {
      for (final i in listed) ...[i.itemUuid, ?i.parentItemUuid],
    });
    final children = [
      for (final i in listed)
        if (i.parentItemUuid != null &&
            known.contains(i.parentItemUuid) &&
            !known.contains(i.itemUuid))
          i,
    ];
    if (children.isNotEmpty) await adoptChildren(bindingToken, children);
  }

  /// Adopts every listed item this binding has no row for, when it is
  /// top-level or its parent is known (or adopted earlier in [listed]): work
  /// staged on another device or before a reset. No source, so it
  /// is never transferred from here. A listed item is always represented by
  /// a row of this binding; a row of another binding is dead. A
  /// finished top-level item (imported, duplicate, cancelled, expired) is not
  /// adopted; one still waiting for its bytes is stored `on_other_device`.
  Future<void> adoptListedItems(
    String bindingToken,
    List<UploadItem> listed,
  ) async {
    final known = await _knownAmong(bindingToken, {
      for (final i in listed) ...[i.itemUuid, ?i.parentItemUuid],
    });
    final adopt = <UploadItem>[];
    for (final i in listed) {
      if (known.contains(i.itemUuid)) continue;
      if (i.parentItemUuid != null && !known.contains(i.parentItemUuid)) {
        continue;
      }
      // Finished work elsewhere has nothing left to do here.
      if (i.parentItemUuid == null && endedStates.contains(i.rawState)) {
        continue;
      }
      known.add(i.itemUuid);
      adopt.add(i);
    }
    if (adopt.isNotEmpty) await adoptChildren(bindingToken, adopt);
  }

  /// Adds a row of [bindingToken] for each listed item (a ZIP child or an
  /// adopted item). A row of this binding is never touched; a row with the
  /// same item of another binding (an earlier sign-in) is dead and is deleted
  /// first, so the item is adopted afresh. Such a row has no source
  /// and is never sent. A row of a token a log-out kept is not dead: it waits
  /// for the same user's take-over, so its item is skipped (the insert below
  /// is ignored on its key) and the take-over gives the row back.
  Future<void> adoptChildren(
    String bindingToken,
    List<UploadItem> children,
  ) async {
    final kept = [
      for (final t in await _keptTokens())
        if (t != bindingToken) t,
    ];
    await _binding.runFenced(bindingToken, () async {
      final now = _clock.nowUtcMs();
      for (final c in children) {
        await (_db.delete(_db.uploadIntents)..where(
              (t) =>
                  t.itemUuid.equals(c.itemUuid) &
                  t.localBindingId.equals(bindingToken).not() &
                  t.localBindingId.isNotIn(kept),
            ))
            .go();
        await _db
            .into(_db.uploadIntents)
            .insert(
              UploadIntentsCompanion.insert(
                itemUuid: c.itemUuid,
                batchUuid: c.batchUuid,
                parentItemUuid: Value(c.parentItemUuid),
                selectionIndex: c.selectionIndex,
                displayName: c.filename,
                expectedLength: Value(c.expectedBytes),
                // Bytes a top-level item still needs are on another device.
                lastState:
                    c.parentItemUuid == null &&
                        UploadIntentState.awaitingBytes.contains(c.rawState)
                    ? UploadIntentState.onOtherDevice
                    : c.rawState,
                lastErrorCode: Value(c.error?.code),
                localBindingId: bindingToken,
                createdAt: now,
                updatedAt: now,
              ),
              mode: InsertMode.insertOrIgnore,
            );
      }
    });
  }

  /// The one mirror rule for a fresh server read: a row still
  /// `review_ready`, `duplicate_conflict`, `on_other_device`, `failed` or
  /// `expanded` locally takes
  /// the state and error code of an item the server now reports differently.
  /// A read that agrees never touches the row; submitted or committing rows
  /// are never written, and an `on_other_device` row is not flipped back by a
  /// read that still waits for bytes (allocated, receiving, transferring).
  /// Over a reviewable row only an ended state (imported, duplicate,
  /// cancelled, expired) or `failed` is mirrored, never one reviewable state
  /// over the other (reads are not ordered against local writes). A `failed`
  /// row takes any other state that does not wait for bytes (a retry, cancel
  /// or expiry done elsewhere), never one that does: this device writes
  /// `failed` over a refused send the server still waits for. Between
  /// `failed` and a reviewable state the read that lands last wins, so a
  /// late read (also one that began before a retry) is taken back by the
  /// next read. An unpacked archive (`expanded`) takes only an ended state.
  Future<void> mirrorReviewStates(
    String bindingToken,
    List<UploadItem> items,
  ) => _binding.runFenced(bindingToken, () async {
    for (final item in items) {
      final ended = endedStates.contains(item.rawState);
      final waitsForBytes = awaitingOrReceivingBytesStates.contains(
        item.rawState,
      );
      final from = {
        if (ended || item.rawState == ServerItemState.failed)
          ...reviewableStates,
        if (ended) ServerItemState.expanded,
        if (!waitsForBytes) ...{
          UploadIntentState.onOtherDevice,
          ServerItemState.failed,
        },
      }.difference({item.rawState});
      if (from.isEmpty) continue;
      // A file the app cancelled itself after a 413 or a permission refusal
      // at content stays failed with its code: the server's cancelled is not
      // a cancel the person made.
      final keepsRefusal = item.rawState == ServerItemState.cancelled;
      await (_db.update(_db.uploadIntents)..where(
            (t) =>
                t.itemUuid.equals(item.itemUuid) &
                t.localBindingId.equals(bindingToken) &
                t.lastState.isIn(from) &
                (keepsRefusal
                    ? (t.lastState.equals(ServerItemState.failed) &
                              t.lastErrorCode.isNotNull() &
                              t.lastErrorCode.isIn(const [
                                storageLimitExceededCode,
                                uploadTooLargeCode,
                                libraryPermissionDeniedCode,
                              ]))
                          .not()
                    : const Constant(true)),
          ))
          .write(
            UploadIntentsCompanion(
              lastState: Value(item.rawState),
              lastErrorCode: Value(item.error?.code),
              updatedAt: Value(_clock.nowUtcMs()),
            ),
          );
    }
  });

  /// Stores the server's `retryable` flag of each listed item: the flag of
  /// an item the server holds as `failed`, null for any other item (the
  /// server also flags `allocated` items after a dead transfer; only a
  /// failed item offers Retry). A row that already holds the value is not
  /// written; nor is a failed row that holds `upload_archive_children_held`
  /// (its Retry was refused and stays off until the archive is cancelled and
  /// added again). One fenced transaction.
  Future<void> storeRetryable(
    String bindingToken,
    Iterable<UploadItem> items,
  ) => _binding.runFenced(bindingToken, () async {
    for (final item in items) {
      final flag = item.rawState == ServerItemState.failed
          ? item.error?.retryable
          : null;
      await (_db.update(_db.uploadIntents)..where(
            (t) =>
                t.itemUuid.equals(item.itemUuid) &
                t.localBindingId.equals(bindingToken) &
                (flag == null
                    ? t.lastErrorRetryable.isNotNull()
                    : (t.lastErrorRetryable.isNull() |
                              t.lastErrorRetryable.equals(!flag)) &
                          // A refused Retry stays refused: the server
                          // still flags the archive retryable.
                          (t.lastErrorCode.isNull() |
                              t.lastErrorCode
                                  .equals('upload_archive_children_held')
                                  .not())),
          ))
          .write(UploadIntentsCompanion(lastErrorRetryable: Value(flag)));
    }
  });

  /// Writes the present values (an explicit `Value(null)` clears a column)
  /// and `updated_at` to the rows, in one fenced transaction. With
  /// [onlyIfStateIn], only rows whose `last_state` is in the set are written
  /// (a write based on an earlier read never overwrites a newer state).
  Future<void> update(
    String bindingToken,
    List<String> itemUuids, {
    Value<String> lastState = const Value.absent(),
    Value<String?> lastErrorCode = const Value.absent(),
    Value<bool?> lastErrorRetryable = const Value.absent(),
    Value<UploadSourceDescriptor?> source = const Value.absent(),
    Value<String?> expectedSha256 = const Value.absent(),
    Value<int?> expectedLength = const Value.absent(),
    Value<String?> transferOperationUuid = const Value.absent(),
    Value<String?> operationUuid = const Value.absent(),
    Value<int?> reviewGeneration = const Value.absent(),
    Value<String?> draftJson = const Value.absent(),
    Set<String>? onlyIfStateIn,
  }) => _binding.runFenced(bindingToken, () async {
    final now = _clock.nowUtcMs();
    for (final chunk in _chunked(itemUuids)) {
      await (_db.update(_db.uploadIntents)..where(
            (t) =>
                t.itemUuid.isIn(chunk) &
                t.localBindingId.equals(bindingToken) &
                (onlyIfStateIn == null
                    ? const Constant(true)
                    : t.lastState.isIn(onlyIfStateIn)),
          ))
          .write(
            UploadIntentsCompanion(
              lastState: lastState,
              lastErrorCode: lastErrorCode,
              lastErrorRetryable: lastErrorRetryable,
              sourcePath: source.present
                  ? Value(source.value?.path)
                  : const Value.absent(),
              sourceMtimeMs: source.present
                  ? Value(source.value?.mtimeMs)
                  : const Value.absent(),
              expectedSha256: expectedSha256,
              expectedLength: expectedLength,
              transferOperationUuid: transferOperationUuid,
              operationUuid: operationUuid,
              reviewGeneration: reviewGeneration,
              draftJson: draftJson,
              updatedAt: Value(now),
            ),
          );
    }
  });

  SimpleSelectStatement<$UploadIntentsTable, UploadIntent> _query(
    String bindingToken,
  ) => _db.select(_db.uploadIntents)
    ..where((t) => t.localBindingId.equals(bindingToken))
    ..orderBy([
      (t) => OrderingTerm.asc(t.createdAt),
      (t) => OrderingTerm.asc(t.batchUuid),
      (t) => OrderingTerm.asc(t.selectionIndex),
      (t) => OrderingTerm.asc(t.itemUuid),
    ]);

  @visibleForTesting
  Future<List<UploadIntentRecord>> forBinding(String bindingToken) async => [
    for (final r in await _query(bindingToken).get())
      UploadIntentRecord._fromRow(r),
  ];

  /// The row of [itemUuid] in this binding, or null: one primary-key read.
  Future<UploadIntentRecord?> find(String bindingToken, String itemUuid) async {
    final query = _db.select(_db.uploadIntents)
      ..where(
        (t) =>
            t.itemUuid.equals(itemUuid) & t.localBindingId.equals(bindingToken),
      );
    final row = await query.getSingleOrNull();
    return row == null ? null : UploadIntentRecord._fromRow(row);
  }

  /// The rows of this binding whose last state is one of [states], in the
  /// display order, read through `idx_upload_intents_state`: a pass takes
  /// the states it acts on and never every row of the sign-in.
  Future<List<UploadIntentRecord>> forBindingInStates(
    String bindingToken,
    Set<String> states,
  ) async => [
    for (final r in await (_query(
      bindingToken,
    )..where((t) => t.lastState.isIn(states))).get())
      UploadIntentRecord._fromRow(r),
  ];

  /// The oldest [limit] rows of this binding still waiting for their
  /// allocation (`allocating`), in the display order: a pass reads as many
  /// as the window of unsent files has room for, never every waiting file.
  /// With [excludeRunsInState], the rows of a run in that state are passed
  /// over (a run waiting for its folder never holds the others back). One
  /// statement through `idx_upload_intents_state`, which holds the rows in
  /// the display order (state, then `created_at`, `batch_uuid`,
  /// `selection_index`, `item_uuid`), so SQLite stops after [limit] rows and
  /// sorts nothing; a [limit] of 0 reads nothing.
  Future<List<UploadIntentRecord>> oldestWaiting(
    String bindingToken, {
    required int limit,
    String? excludeRunsInState,
  }) async {
    if (limit <= 0) return const [];
    final query = _query(bindingToken)
      ..where(
        (t) => _notInRunsInState(
          bindingToken,
          t.lastState.equals(UploadIntentState.allocating),
          excludeRunsInState,
        ),
      )
      ..limit(limit);
    return [for (final r in await query.get()) UploadIntentRecord._fromRow(r)];
  }

  /// The rows of [batchUuids] of this binding whose last state is one of
  /// [states], in the display order: a whole batch, never more than one
  /// batch's rows each. An empty set reads nothing.
  Future<List<UploadIntentRecord>> forBatches(
    String bindingToken,
    Set<String> batchUuids,
    Set<String> states,
  ) async => batchUuids.isEmpty
      ? const []
      : [
          for (final r
              in await (_query(bindingToken)..where(
                    (t) =>
                        t.batchUuid.isIn(batchUuids) & t.lastState.isIn(states),
                  ))
                  .get())
            UploadIntentRecord._fromRow(r),
        ];

  /// For each batch of this binding with a row whose last state is one of
  /// [states], the states among them: one statement through
  /// `idx_upload_intents_state` that returns a row per batch and state,
  /// never one per file. The batches come in the display order of their
  /// first such row.
  Future<Map<String, Set<String>>> batchStates(
    String bindingToken,
    Set<String> states,
  ) async {
    final t = _db.uploadIntents;
    final first = t.createdAt.min();
    final query = _db.selectOnly(t)
      ..addColumns([t.batchUuid, t.lastState, first])
      ..where(t.localBindingId.equals(bindingToken) & t.lastState.isIn(states))
      ..groupBy([t.batchUuid, t.lastState])
      ..orderBy([OrderingTerm.asc(first), OrderingTerm.asc(t.batchUuid)]);
    final batches = <String, Set<String>>{};
    for (final r in await query.get()) {
      final batch = r.read(t.batchUuid)!;
      (batches[batch] ??= <String>{}).add(r.read(t.lastState)!);
    }
    return batches;
  }

  /// The rows of this binding's run [runId], in the display order, read
  /// through `idx_upload_intents_run` in one statement; [states], when
  /// given, narrows them to those states. A run's Cancel or the end of its
  /// preparation never reads the other runs' rows.
  Future<List<UploadIntentRecord>> forRun(
    String bindingToken,
    String runId, {
    Set<String>? states,
  }) async {
    final query = _query(bindingToken)..where((t) => t.runId.equals(runId));
    if (states != null) query.where((t) => t.lastState.isIn(states));
    return [for (final r in await query.get()) UploadIntentRecord._fromRow(r)];
  }

  /// The rows of this binding whose operation id is one of
  /// [operationUuids]: the intents of the few unresolved review submissions,
  /// whatever their state.
  Future<List<UploadIntentRecord>> forOperations(
    String bindingToken,
    Set<String> operationUuids,
  ) async => operationUuids.isEmpty
      ? const []
      : [
          for (final r in await (_query(
            bindingToken,
          )..where((t) => t.operationUuid.isIn(operationUuids))).get())
            UploadIntentRecord._fromRow(r),
        ];

  /// How many rows of this binding are in one of [states]: one aggregate
  /// through `idx_upload_intents_state`, no row is read. With
  /// [excludeRunsInState], the rows of a run in that state are not counted.
  Future<int> countInStates(
    String bindingToken,
    Set<String> states, {
    String? excludeRunsInState,
  }) async {
    final count = _db.uploadIntents.itemUuid.count();
    final query = _db.selectOnly(_db.uploadIntents)
      ..addColumns([count])
      ..where(
        _notInRunsInState(
          bindingToken,
          _db.uploadIntents.localBindingId.equals(bindingToken) &
              _db.uploadIntents.lastState.isIn(states),
          excludeRunsInState,
        ),
      );
    return (await query.map((r) => r.read(count)).getSingle()) ?? 0;
  }

  /// [where], narrowed to the rows of no run in [runState] (rows of no run
  /// stay); [where] as it is when [runState] is null.
  Expression<bool> _notInRunsInState(
    String bindingToken,
    Expression<bool> where,
    String? runState,
  ) {
    if (runState == null) return where;
    final excluded = _db.selectOnly(_db.uploadRuns)
      ..addColumns([_db.uploadRuns.runId])
      ..where(
        _db.uploadRuns.localBindingId.equals(bindingToken) &
            _db.uploadRuns.state.equals(runState),
      );
    return where &
        (_db.uploadIntents.runId.isNull() |
            _db.uploadIntents.runId.isNotInQuery(excluded));
  }

  /// The newest row of this binding picked from [sourcePath], or null: one
  /// read through `idx_upload_intents_path`.
  Future<UploadIntentRecord?> findByPath(
    String bindingToken,
    String sourcePath,
  ) async {
    final query = _db.select(_db.uploadIntents)
      ..where(
        (t) =>
            t.localBindingId.equals(bindingToken) &
            t.sourcePath.equals(sourcePath),
      )
      ..orderBy([(t) => OrderingTerm.desc(t.createdAt)])
      ..limit(1);
    final row = await query.getSingleOrNull();
    return row == null ? null : UploadIntentRecord._fromRow(row);
  }

  /// The row of run [runId] picked from [sourcePath], or null: one read
  /// through `idx_upload_intents_path`. A resumed run's file the run
  /// already holds.
  Future<UploadIntentRecord?> findInRunByPath(
    String bindingToken,
    String runId,
    String sourcePath,
  ) async {
    final query = _db.select(_db.uploadIntents)
      ..where(
        (t) =>
            t.localBindingId.equals(bindingToken) &
            t.sourcePath.equals(sourcePath) &
            t.runId.equals(runId),
      )
      ..limit(1);
    final row = await query.getSingleOrNull();
    return row == null ? null : UploadIntentRecord._fromRow(row);
  }

  /// The newest intent of this binding still waiting for bytes with this
  /// digest and length, or null.
  Future<UploadIntentRecord?> findWaitingByDigest(
    String bindingToken, {
    required String sha256,
    required int length,
  }) async {
    final waitingForFolder = _db.selectOnly(_db.uploadRuns)
      ..addColumns([_db.uploadRuns.runId])
      ..where(
        _db.uploadRuns.localBindingId.equals(bindingToken) &
            _db.uploadRuns.state.equals(UploadRunState.needsFolder),
      );
    final query = _db.select(_db.uploadIntents)
      ..where(
        (t) =>
            t.localBindingId.equals(bindingToken) &
            t.expectedSha256.equals(sha256) &
            t.expectedLength.equals(length) &
            t.lastState.isIn(waitingForBytesStates) &
            (t.runId.isNull() | t.runId.isNotInQuery(waitingForFolder)),
      )
      ..orderBy([(t) => OrderingTerm.desc(t.createdAt)])
      ..limit(1);
    final row = await query.getSingleOrNull();
    return row == null ? null : UploadIntentRecord._fromRow(row);
  }

  /// What a log-out would drop, over every binding's rows (kept rows of an
  /// ended sign-in included): one aggregate for the three plain counts, and
  /// the `draft_json` of the reviewable rows that have one, for the caller to
  /// count with the one draft rule. No row is read whole. Read-only.
  Future<
    ({int unsent, int unsentReviews, int unsentCancels, List<String> drafts})
  >
  lossCounts() async {
    String marks(Set<String> states) =>
        List.filled(states.length, '?').join(',');
    final aggregate = await _db
        .customSelect(
          'SELECT '
          'COALESCE(SUM(parent_item_uuid IS NULL '
          'AND expected_sha256 IS NOT NULL '
          'AND last_state IN (${marks(unsentStates)})), 0) AS unsent, '
          'COALESCE(SUM(last_state = ?), 0) AS reviews, '
          'COALESCE(SUM(last_state = ?), 0) AS cancels '
          'FROM upload_intents',
          variables: [
            for (final s in unsentStates) Variable<String>(s),
            Variable<String>(UploadIntentState.reviewSubmitted),
            Variable<String>(UploadIntentState.cancelling),
          ],
          readsFrom: {_db.uploadIntents},
        )
        .getSingle();
    final drafts = await _db
        .customSelect(
          'SELECT draft_json FROM upload_intents '
          'WHERE last_state IN (${marks(reviewableStates)}) '
          'AND draft_json IS NOT NULL',
          variables: [for (final s in reviewableStates) Variable<String>(s)],
          readsFrom: {_db.uploadIntents},
        )
        .get();
    return (
      unsent: aggregate.read<int>('unsent'),
      unsentReviews: aggregate.read<int>('reviews'),
      unsentCancels: aggregate.read<int>('cancels'),
      drafts: [for (final r in drafts) r.read<String>('draft_json')],
    );
  }

  /// The top-level rows of this binding under [filter] (a ZIP's files are
  /// listed under their archive, never as rows), in the display order, [limit]
  /// rows from [offset]: one statement through `idx_upload_intents_order`,
  /// whose columns are the order, so no sort is needed. The index also holds
  /// what the filter looks at, so SQLite reads only the rows it returns from
  /// the table.
  SimpleSelectStatement<$UploadIntentsTable, UploadIntent> _pageQuery(
    String bindingToken,
    int offset,
    int limit,
    UploadFilter filter,
  ) => _db.select(_db.uploadIntents)
    ..where((t) {
      final listed =
          t.localBindingId.equals(bindingToken) & t.parentItemUuid.isNull();
      return filter == UploadFilter.all ? listed : listed & _isUnder(filter);
    })
    ..orderBy([
      (t) => OrderingTerm.asc(t.createdAt),
      (t) => OrderingTerm.asc(t.batchUuid),
      (t) => OrderingTerm.asc(t.selectionIndex),
      (t) => OrderingTerm.asc(t.itemUuid),
    ])
    ..limit(limit, offset: offset);

  /// One page of the Uploads list: see [_pageQuery].
  Future<List<UploadIntentRecord>> page(
    String bindingToken, {
    required int offset,
    required int limit,
    UploadFilter filter = UploadFilter.all,
  }) async => [
    for (final r in await _pageQuery(bindingToken, offset, limit, filter).get())
      UploadIntentRecord._fromRow(r),
  ];

  /// [page], live: emitted again only when a row of this page differs from
  /// the last emission. Drift's row class compares every column, so a write
  /// to a row on another page, or one that changes no column, is no emission.
  /// Under a [filter] the statement walks the index past the rows it leaves
  /// out, so it runs at most once per [countGap].
  Stream<List<UploadIntentRecord>> watchPage(
    String bindingToken, {
    required int offset,
    required int limit,
    UploadFilter filter = UploadFilter.all,
  }) {
    final page = _pageQuery(bindingToken, offset, limit, filter);
    final rows = filter == UploadFilter.all
        ? page.watch()
        : _throttled(page, {_db.uploadIntents, _db.uploadRuns});
    return rows
        .distinct(listEquals)
        .map((rows) => [for (final r in rows) UploadIntentRecord._fromRow(r)]);
  }

  /// The grouped statement behind [watchRunCounts]: one pass over the run
  /// index, covering (binding, run, state), never a read of the rows.
  static const runCountsSql =
      'SELECT run_id, last_state, COUNT(*) AS n FROM upload_intents '
      'WHERE local_binding_id = ? AND run_id IS NOT NULL '
      'GROUP BY run_id, last_state';

  /// Run id to last state to the number of intents, for this binding, from
  /// one grouped query through `idx_upload_intents_run`. Re-emitted when an
  /// intent changes, only when a count differs from the last emission. An
  /// intent with no run (adopted from the server, or a file of an unpacked ZIP)
  /// is in no run's counts.
  Stream<Map<String, Map<String, int>>> watchRunCounts(String bindingToken) =>
      _throttled(_runCountsQuery(bindingToken), {
        _db.uploadIntents,
      }).map(_runCountsOf).distinct(_sameRunCounts);

  static bool _sameRunCounts(
    Map<String, Map<String, int>> a,
    Map<String, Map<String, int>> b,
  ) =>
      a.length == b.length &&
      a.entries.every((e) {
        final other = b[e.key];
        return other != null && _sameCounts(e.value, other);
      });

  /// The grouped statement behind [batchCounts]: one batch's rows through
  /// `idx_upload_intents_batch`, a row per state.
  static const batchCountsSql =
      'SELECT last_state, COUNT(*) AS n FROM upload_intents '
      'WHERE local_binding_id = ? AND batch_uuid = ? GROUP BY last_state';

  /// Last state to the number of this binding's intents of [batchUuid], from
  /// one grouped query: what page entry compares with the batch's counts on
  /// the server. Empty when no row here is of that batch.
  Future<Map<String, int>> batchCounts(
    String bindingToken,
    String batchUuid,
  ) async => {
    for (final r
        in await _db
            .customSelect(
              batchCountsSql,
              variables: [
                Variable<String>(bindingToken),
                Variable<String>(batchUuid),
              ],
              readsFrom: {_db.uploadIntents},
            )
            .get())
      r.read<String>('last_state'): r.read<int>('n'),
  };

  /// The counts of [watchRunCounts], read once: a pass settles its runs from
  /// them and reads no intent row.
  Future<Map<String, Map<String, int>>> runCounts(String bindingToken) async =>
      _runCountsOf(await _runCountsQuery(bindingToken).get());

  Selectable<QueryRow> _runCountsQuery(String bindingToken) => _db.customSelect(
    runCountsSql,
    variables: [Variable<String>(bindingToken)],
    readsFrom: {_db.uploadIntents},
  );

  static Map<String, Map<String, int>> _runCountsOf(List<QueryRow> rows) {
    final counts = <String, Map<String, int>>{};
    for (final r in rows) {
      (counts[r.read<String>('run_id')] ??= {})[r.read<String>('last_state')] =
          r.read<int>('n');
    }
    return counts;
  }

  /// The grouped statement behind [watchStateCounts]: one pass over the
  /// state index, covering (binding, state), never a read of the rows.
  static const stateCountsSql =
      'SELECT last_state, COUNT(*) AS n FROM upload_intents '
      'WHERE local_binding_id = ? GROUP BY last_state';

  /// Last state to the number of intents, over every intent of this binding
  /// with or without a run, from one grouped query through
  /// `idx_upload_intents_state`. Emits again only when the map differs from
  /// the last one.
  Stream<Map<String, int>> watchStateCounts(String bindingToken) =>
      _throttled(
            _db.customSelect(
              stateCountsSql,
              variables: [Variable<String>(bindingToken)],
              readsFrom: {_db.uploadIntents},
            ),
            {_db.uploadIntents},
          )
          .map(
            (rows) => {
              for (final r in rows)
                r.read<String>('last_state'): r.read<int>('n'),
            },
          )
          .distinct(_sameCounts);

  /// The group of a `review_ready` row the server will refuse again: it needs
  /// attention, not review (one key of [watchTopLevelCounts]).
  static const refusedReviewGroup = 'review_ready:refused';

  /// The group of a top-level row that needs its bytes from this device while
  /// its run waits for its folder: the person is asked for the folder, and
  /// nothing moves until it is picked (one key of [watchTopLevelCounts]).
  static const waitingForFolderGroup = 'needs_folder:waiting';

  /// The start of the group of an `on_other_device` row whose bytes are not on
  /// this device: the key is this and the row's batch, because whether another
  /// device is sending that batch is known only to the page.
  static const otherDeviceGroupPrefix = 'on_other_device:';

  /// The derived group key of a top-level row as SQL, where `?1` is the
  /// sign-in: the last state, except for a refused review, for a file that
  /// needs its bytes while its run waits for its folder, and for an adopted
  /// `on_other_device` row, which gives [otherDevice]. A file waiting for its
  /// folder is found through its batch, which holds the files of one run.
  static String _groupSql({required String otherDevice}) =>
      'CASE '
      "WHEN last_state = '${ServerItemState.reviewReady}' "
      'AND last_error_code IN '
      "(${serverRefusedReviewCodes.map((c) => "'$c'").join(', ')}) "
      "THEN '$refusedReviewGroup' "
      'WHEN last_state IN '
      "(${needsBytesHereStates.map((c) => "'$c'").join(', ')}) "
      'AND batch_uuid IN (SELECT batch_uuid FROM upload_intents '
      'WHERE local_binding_id = ?1 AND run_id IN '
      '(SELECT run_id FROM upload_runs '
      "WHERE state = '${UploadRunState.needsFolder}')) "
      "THEN '$waitingForFolderGroup' "
      "WHEN last_state = '${UploadIntentState.onOtherDevice}' "
      "AND expected_sha256 IS NULL "
      'THEN $otherDevice ELSE last_state END';

  /// The grouped statement behind [watchTopLevelCounts]: the top-level rows
  /// of one sign-in (`parent_item_uuid IS NULL`) by [_groupSql]. It reads the
  /// indexes `idx_upload_intents_top_counts` and `idx_upload_intents_run`
  /// alone, which hold every column it uses, so no row of the table is read.
  static final topLevelCountsSql =
      'SELECT '
      '${_groupSql(otherDevice: "'$otherDeviceGroupPrefix' || batch_uuid")} '
      'AS grp, COUNT(*) AS n FROM upload_intents '
      'WHERE local_binding_id = ?1 AND parent_item_uuid IS NULL GROUP BY grp';

  /// Group key to the number of top-level intents (the list's rows: a ZIP's
  /// files are counted under their archive) of this binding, from one grouped
  /// query: the keys are the Uploads header's own groups, see
  /// [refusedReviewGroup] and [otherDeviceGroupPrefix]. Emits again only when
  /// the map differs from the last one.
  Stream<Map<String, int>> watchTopLevelCounts(String bindingToken) =>
      _throttled(
            _db.customSelect(
              topLevelCountsSql,
              variables: [Variable<String>(bindingToken)],
              readsFrom: {_db.uploadIntents, _db.uploadRuns},
            ),
            {_db.uploadIntents, _db.uploadRuns},
          )
          .map(
            (rows) => {
              for (final r in rows) r.read<String>('grp'): r.read<int>('n'),
            },
          )
          .distinct(_sameCounts);

  static const _filterOfGroup = {
    ...uploadFilterOfState,
    refusedReviewGroup: UploadFilter.failed,
    waitingForFolderGroup: UploadFilter.waiting,
    otherDeviceGroupPrefix: UploadFilter.waiting,
  };

  /// The chip of the rows of [group], a key of [watchTopLevelCounts];
  /// [UploadFilter.all] = under All only, as is a state this app does not know.
  static UploadFilter filterOfGroup(String group) =>
      _filterOfGroup[group.startsWith(otherDeviceGroupPrefix)
          ? otherDeviceGroupPrefix
          : group] ??
      UploadFilter.all;

  /// Whether a row of [_pageQuery], whose first variable is the sign-in, is
  /// under [filter] by [filterOfGroup].
  static Expression<bool> _isUnder(UploadFilter filter) {
    final groups = [
      for (final e in _filterOfGroup.entries)
        if (e.value == filter) "'${e.key}'",
    ];
    return CustomExpression(
      '${_groupSql(otherDevice: "'$otherDeviceGroupPrefix'")} '
      'IN (${groups.join(', ')})',
    );
  }

  /// How many rows of [groups], an emission of [watchTopLevelCounts], are
  /// under [filter].
  static int countUnder(Map<String, int> groups, UploadFilter filter) => [
    for (final e in groups.entries)
      if (filter == UploadFilter.all || filterOfGroup(e.key) == filter) e.value,
  ].fold(0, (sum, n) => sum + n);

  /// The least time between two starts of a count or of a filtered page's
  /// read: a folder run of tens of thousands of files writes `upload_intents`
  /// several times per file, and a pass over every intent after each write
  /// would keep the database busy for the whole run. What a person reads is at
  /// most this much late.
  static const countGap = Duration(milliseconds: 500);

  Stream<List<T>> _throttled<T>(
    Selectable<T> select,
    Set<ResultSetImplementation<dynamic, dynamic>> tables,
  ) => throttledRows(_db, select, tables: tables, gap: countGap);

  static bool _sameCounts(Map<String, int> a, Map<String, int> b) =>
      a.length == b.length && a.entries.every((e) => b[e.key] == e.value);

  /// The intents of one batch of this binding, in the display order, read
  /// through `idx_upload_intents_batch`; live.
  Stream<List<UploadIntentRecord>> watchBatch(
    String bindingToken,
    String batchUuid,
  ) => (_query(bindingToken)..where((t) => t.batchUuid.equals(batchUuid)))
      .watch()
      .map((rows) => [for (final r in rows) UploadIntentRecord._fromRow(r)]);

  /// The intents of [batchUuids] of this binding, in the display order,
  /// live, from one watched statement: what a review across several batches
  /// shows. Up to [_idsPerStatement] batches it reads `batch_uuid IN (…)`
  /// through `idx_upload_intents_batch`; above that, one statement over this
  /// binding's rows, kept to [batchUuids] here (one statement binds at most
  /// [_idsPerStatement] ids). Emitted again after every write to the table,
  /// as [watchBatch] is. An empty list emits one empty list and reads
  /// nothing.
  Stream<List<UploadIntentRecord>> watchBatches(
    String bindingToken,
    List<String> batchUuids,
  ) {
    if (batchUuids.isEmpty) return Stream.value(const []);
    if (batchUuids.length <= _idsPerStatement) {
      return (_query(
        bindingToken,
      )..where((t) => t.batchUuid.isIn(batchUuids))).watch().map(
        (rows) => [for (final r in rows) UploadIntentRecord._fromRow(r)],
      );
    }
    final listed = batchUuids.toSet();
    return _query(bindingToken).watch().map(
      (rows) => [
        for (final r in rows)
          if (listed.contains(r.batchUuid)) UploadIntentRecord._fromRow(r),
      ],
    );
  }

  /// Deletes the intents of [runId] that were never allocated, and the
  /// prepared allocation records of their batches, in one fenced
  /// transaction: the server never had them. An intent counts when it is
  /// still `allocating` and its batch's allocation was never sent (no record,
  /// or one that is only `prepared`); a batch the server may have seen is
  /// left alone. A file of such a batch the person cancelled (`cancelling`)
  /// ends `cancelled` in the same transaction. A record stays while another
  /// intent of its batch waits for the allocation (`allocating` or
  /// `cancelling`). A batch named [spare] (one being allocated now) is left
  /// alone. Returns the number of intents deleted.
  Future<int> dropUnallocated(
    String bindingToken,
    String runId, {
    String? spare,
  }) => _binding.runFenced(bindingToken, () async {
    final unsent =
        await (_db.select(_db.uploadIntents)..where(
              (t) =>
                  t.localBindingId.equals(bindingToken) &
                  t.runId.equals(runId) &
                  t.lastState.isIn(const [
                    UploadIntentState.allocating,
                    UploadIntentState.cancelling,
                  ]),
            ))
            .get();
    final waiting = [
      for (final r in unsent)
        if (r.lastState == UploadIntentState.allocating) r,
    ];
    final neverSent = <String>{};
    for (final batch in {for (final r in unsent) r.batchUuid}) {
      final record =
          await (_db.select(_db.durableSubmissions)..where(
                (t) =>
                    t.operationUuid.equals(batch) &
                    t.localBindingId.equals(bindingToken),
              ))
              .getSingleOrNull();
      if (batch != spare && (record == null || record.state == 'prepared')) {
        neverSent.add(batch);
      }
    }
    final dropping = [
      for (final r in waiting)
        if (neverSent.contains(r.batchUuid)) r.itemUuid,
    ];
    final ending = [
      for (final r in unsent)
        if (r.lastState == UploadIntentState.cancelling &&
            neverSent.contains(r.batchUuid))
          r.itemUuid,
    ];
    if (dropping.isEmpty && ending.isEmpty) return 0;
    for (final chunk in _chunked(dropping)) {
      await (_db.delete(_db.uploadIntents)..where(
            (t) =>
                t.localBindingId.equals(bindingToken) & t.itemUuid.isIn(chunk),
          ))
          .go();
    }
    await update(
      bindingToken,
      ending,
      lastState: const Value(ServerItemState.cancelled),
      lastErrorCode: const Value(null),
      onlyIfStateIn: const {UploadIntentState.cancelling},
    );
    for (final batch in neverSent) {
      final left =
          await (_db.select(_db.uploadIntents)..where(
                (t) =>
                    t.localBindingId.equals(bindingToken) &
                    t.batchUuid.equals(batch) &
                    t.lastState.isIn(const [
                      UploadIntentState.allocating,
                      UploadIntentState.cancelling,
                    ]),
              ))
              .get();
      if (left.isNotEmpty) continue;
      await (_db.delete(_db.durableSubmissions)..where(
            (t) =>
                t.operationUuid.equals(batch) &
                t.localBindingId.equals(bindingToken) &
                t.state.equals('prepared'),
          ))
          .go();
    }
    return dropping.length;
  });

  /// Deletes the intents of [runId] whose allocation the server refused for
  /// the storage limit (`rejected` with [storageLimitExceededCode]), and the
  /// refused allocation records of their batches, in one fenced transaction:
  /// the server never had them, and the run's `not_sent_limit` already
  /// counts them. A file refused at its content request (`failed` with that
  /// code) is left alone: the server held it. A record stays while another
  /// intent of its batch remains. Returns the number of intents deleted.
  Future<int> dropRefusedAtLimit(String bindingToken, String runId) =>
      _binding.runFenced(bindingToken, () async {
        final refused =
            await (_db.select(_db.uploadIntents)..where(
                  (t) =>
                      t.localBindingId.equals(bindingToken) &
                      t.runId.equals(runId) &
                      t.lastState.equals(UploadIntentState.rejected) &
                      t.lastErrorCode.equals(storageLimitExceededCode),
                ))
                .get();
        if (refused.isEmpty) return 0;
        for (final chunk in _chunked([for (final r in refused) r.itemUuid])) {
          await (_db.delete(_db.uploadIntents)..where(
                (t) =>
                    t.localBindingId.equals(bindingToken) &
                    t.itemUuid.isIn(chunk),
              ))
              .go();
        }
        for (final batch in {for (final r in refused) r.batchUuid}) {
          final left =
              await (_db.select(_db.uploadIntents)..where(
                    (t) =>
                        t.localBindingId.equals(bindingToken) &
                        t.batchUuid.equals(batch),
                  ))
                  .get();
          if (left.isNotEmpty) continue;
          await (_db.delete(_db.durableSubmissions)..where(
                (t) =>
                    t.operationUuid.equals(batch) &
                    t.localBindingId.equals(bindingToken) &
                    t.state.equals(SubmissionState.rejected.name),
              ))
              .go();
        }
        return refused.length;
      });

  /// The rows of [runId] the app cancelled itself after a 413 or a permission
  /// refusal at content: `all` is the rows `failed` with
  /// [storageLimitExceededCode], [uploadTooLargeCode] or
  /// [libraryPermissionDeniedCode]; `failed` is the part with
  /// [uploadTooLargeCode] or [libraryPermissionDeniedCode], which the run's
  /// tally adds to "failed". One grouped count through
  /// `idx_upload_intents_run`. A read; it needs no fence.
  Future<({int all, int failed})> selfCancelledCounts(
    String bindingToken,
    String runId,
  ) async {
    final rows = await _db
        .customSelect(
          selfCancelledCountsSql,
          variables: [
            Variable<String>(bindingToken),
            Variable<String>(runId),
            Variable<String>(ServerItemState.failed),
            Variable<String>(storageLimitExceededCode),
            Variable<String>(uploadTooLargeCode),
            Variable<String>(libraryPermissionDeniedCode),
          ],
          readsFrom: {_db.uploadIntents},
        )
        .get();
    var all = 0;
    var failed = 0;
    for (final r in rows) {
      final n = r.read<int>('n');
      all += n;
      if (r.read<String>('last_error_code') != storageLimitExceededCode) {
        failed += n;
      }
    }
    return (all: all, failed: failed);
  }

  /// The statement behind [selfCancelledCounts]; its six variables are the
  /// binding, the run, `failed` and the three refusal codes.
  static const selfCancelledCountsSql =
      'SELECT last_error_code, COUNT(*) AS n FROM upload_intents '
      'WHERE local_binding_id = ?1 AND run_id = ?2 AND last_state = ?3 '
      'AND last_error_code IN (?4, ?5, ?6) GROUP BY last_error_code';

  /// For each of [batchUuids] that has intents of this sign-in, the run its
  /// intents belong to (null when they carry none: rows adopted from the
  /// server). A batch's intents share one run. One grouped statement through
  /// `idx_upload_intents_batch`; an empty set reads nothing. A read; it needs
  /// no fence.
  Future<Map<String, String?>> batchRuns(
    String bindingToken,
    Set<String> batchUuids,
  ) async {
    if (batchUuids.isEmpty) return const {};
    final marks = List.filled(batchUuids.length, '?').join(', ');
    final rows = await _db
        .customSelect(
          'SELECT batch_uuid, MAX(run_id) AS run_id FROM upload_intents '
          'WHERE local_binding_id = ? AND batch_uuid IN ($marks) '
          'GROUP BY batch_uuid',
          variables: [
            Variable<String>(bindingToken),
            for (final b in batchUuids) Variable<String>(b),
          ],
          readsFrom: {_db.uploadIntents},
        )
        .get();
    return {
      for (final r in rows)
        r.read<String>('batch_uuid'): r.read<String?>('run_id'),
    };
  }

  /// For every batch of this sign-in that still has a file waiting here for
  /// its bytes (`allocated`, `transferring`, `receiving`, `needs_reselect`,
  /// `source_changed`: the states a run's Cancel cancels), the run its
  /// intents belong to (null when they carry none). One grouped
  /// statement through `idx_upload_intents_state`. A read; it needs no fence.
  Future<Map<String, String?>> unsentBatchRuns(String bindingToken) async {
    final states = [
      ServerItemState.allocated,
      UploadIntentState.transferring,
      ServerItemState.receiving,
      UploadIntentState.needsReselect,
      UploadIntentState.sourceChanged,
    ];
    final marks = List.filled(states.length, '?').join(', ');
    final rows = await _db
        .customSelect(
          'SELECT batch_uuid, MAX(run_id) AS run_id FROM upload_intents '
          'WHERE local_binding_id = ? AND last_state IN ($marks) '
          'AND batch_uuid IS NOT NULL GROUP BY batch_uuid',
          variables: [
            Variable<String>(bindingToken),
            for (final s in states) Variable<String>(s),
          ],
          readsFrom: {_db.uploadIntents},
        )
        .get();
    return {
      for (final r in rows)
        r.read<String>('batch_uuid'): r.read<String?>('run_id'),
    };
  }

  /// Deletes the intents of [bindingToken] that ended (a state of
  /// [endedStates], `failed` or `rejected`) and were last updated before
  /// [updatedBeforeMs]; an unfinished item is kept at any age. An
  /// `expanded` ZIP parent last updated before the cutoff goes too once no
  /// child row of it is left. In the same
  /// fenced transaction it deletes the runs in a final state (`done`,
  /// `cancelled`, `stopped_at_limit`) last updated before the cutoff that
  /// hold no intent after this; a `preparing`, `sending` or `needs_folder`
  /// run is kept. Returns the operation ids the remaining intents still
  /// reference: their review, transfer and allocation (batch) ids.
  Future<Set<String>> pruneEnded(
    String bindingToken, {
    required int updatedBeforeMs,
  }) => _binding.runFenced(bindingToken, () async {
    await (_db.delete(_db.uploadIntents)..where(
          (t) =>
              t.localBindingId.equals(bindingToken) &
              t.lastState.isIn([
                ...endedStates,
                ServerItemState.failed,
                UploadIntentState.rejected,
              ]) &
              t.updatedAt.isSmallerThanValue(updatedBeforeMs),
        ))
        .go();
    // An unpacked ZIP is not ended, but once no file of it is left its row
    // holds nothing more; one with any file left is kept at any age.
    await _db.customStatement(
      'DELETE FROM upload_intents '
      'WHERE local_binding_id = ? AND last_state = ? AND updated_at < ? '
      'AND NOT EXISTS (SELECT 1 FROM upload_intents c '
      'WHERE c.local_binding_id = upload_intents.local_binding_id '
      'AND c.parent_item_uuid = upload_intents.item_uuid)',
      [bindingToken, ServerItemState.expanded, updatedBeforeMs],
    );
    await _db.customStatement(
      'DELETE FROM upload_runs '
      'WHERE local_binding_id = ? AND updated_at < ? '
      'AND state IN (?, ?, ?) '
      'AND NOT EXISTS (SELECT 1 FROM upload_intents i '
      'WHERE i.local_binding_id = upload_runs.local_binding_id '
      'AND i.run_id = upload_runs.run_id)',
      [
        bindingToken,
        updatedBeforeMs,
        UploadRunState.done,
        UploadRunState.cancelled,
        UploadRunState.stoppedAtLimit,
      ],
    );
    final rows = await _db
        .customSelect(
          'SELECT operation_uuid, transfer_operation_uuid, batch_uuid '
          'FROM upload_intents WHERE local_binding_id = ?',
          variables: [Variable.withString(bindingToken)],
        )
        .get();
    return {
      for (final r in rows) ...[
        r.read<String>('batch_uuid'),
        ?r.readNullable<String>('operation_uuid'),
        ?r.readNullable<String>('transfer_operation_uuid'),
      ],
    };
  });
}

/// Prunes the local records of uploads that ended more than
/// [uploadRetention] ago, and the remembered file digests hashed more than
/// [uploadDigestCacheRetention] ago.
class UploadRecordPruner {
  UploadRecordPruner({
    required UploadIntentStore intents,
    required DurableSubmission submissions,
    required Future<Set<String>?> Function() unfinishedDeletionJobs,
    required DateTime Function() now,
    UploadDigestCacheStore? digestCache,
  }) : _intents = intents,
       _submissions = submissions,
       _unfinishedDeletionJobs = unfinishedDeletionJobs,
       _now = now,
       _digestCache = digestCache;

  final UploadDigestCacheStore? _digestCache;

  final UploadIntentStore _intents;
  final DurableSubmission _submissions;
  final Future<Set<String>?> Function() _unfinishedDeletionJobs;
  final DateTime Function() _now;

  /// The kinds of the upload's request records: the allocation (operation
  /// id = batch uuid), the content transfer (= the intent's transfer
  /// operation id) and the review actions (= the intent's operation id), as
  /// `upload_preparation.dart` and `upload_manager.dart` send them.
  static final _uploadKinds = {
    'upload_allocation',
    'upload_content',
    ...ReviewActionKind.values.map((k) => k.submissionKind),
  };

  /// One pass: the ended intents and empty final runs first, then the
  /// upload request records no remaining intent or batch references, then
  /// the deletion records whose job the server's list of unfinished jobs,
  /// read in this pass, does not name; when that list cannot be read, no
  /// deletion record is pruned. A pass stopped half-way leaves only records
  /// the next pass prunes.
  Future<void> runOnce(String bindingToken) async {
    final cutoff =
        _now().millisecondsSinceEpoch - uploadRetention.inMilliseconds;
    final referenced = await _intents.pruneEnded(
      bindingToken,
      updatedBeforeMs: cutoff,
    );
    await _submissions.pruneOlderThan(
      bindingToken: bindingToken,
      kinds: _uploadKinds,
      updatedBeforeMs: cutoff,
      keep: referenced.contains,
    );
    await _digestCache?.pruneHashedBefore(
      bindingToken,
      _now().millisecondsSinceEpoch - uploadDigestCacheRetention.inMilliseconds,
    );
    final unfinished = await _unfinishedDeletionJobs();
    if (unfinished == null) return;
    await _submissions.pruneOlderThan(
      bindingToken: bindingToken,
      kinds: const {trackDeletionSubmissionKind},
      updatedBeforeMs: cutoff,
      keep: unfinished.contains,
    );
  }
}
