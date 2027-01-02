// The upload runs: one row per file selection, which its intents
// point to. Every write asserts the server binding inside its transaction (a
// write under a stale binding throws BindingFencedException and writes
// nothing), and every read is for one binding. A count is null until known,
// never 0. Model code: imports nothing from `ui/`.
import 'package:drift/drift.dart'
    show BooleanExpressionOperators, OrderingTerm, Value, Variable;
// The generated row class of `upload_runs` is also called `UploadRun`; it is
// reached through the prefix so this file's value type keeps the name.
import 'package:flutter/foundation.dart' show listEquals;
import 'package:frontend/database/database.dart' hide UploadRun;
import 'package:frontend/database/database.dart' as generated show UploadRun;
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/clock.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart'
    show storageLimitExceededCode;
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:uuid/uuid.dart';

class UploadRun {
  const UploadRun({
    required this.runId,
    required this.localBindingId,
    required this.kind,
    required this.label,
    required this.rootPath,
    required this.autoImport,
    required this.state,
    required this.filesFound,
    required this.bytesFound,
    required this.filesPrepared,
    required this.alreadyOnServer,
    required this.leftOut,
    required this.notSentLimit,
    required this.createdAt,
    required this.updatedAt,
  });

  final String runId;
  final String localBindingId;
  final String kind;

  /// What the person sees: never a path.
  final String label;

  /// The picked folder, local only; null for a file selection.
  final String? rootPath;
  final bool autoImport;
  final String state;

  /// Each count is null until known.
  final int? filesFound;
  final int? bytesFound;
  final int? filesPrepared;

  /// The files the library already had, of a folder's run. Those of a file
  /// selection have rows and are not counted here.
  final int? alreadyOnServer;
  final int? leftOut;
  final int? notSentLimit;
  final int createdAt;
  final int updatedAt;

  static UploadRun _fromRow(generated.UploadRun r) => UploadRun(
    runId: r.runId,
    localBindingId: r.localBindingId,
    kind: r.kind,
    label: r.label,
    rootPath: r.rootPath,
    autoImport: r.autoImport,
    state: r.state,
    filesFound: r.filesFound,
    bytesFound: r.bytesFound,
    filesPrepared: r.filesPrepared,
    alreadyOnServer: r.alreadyOnServer,
    leftOut: r.leftOut,
    notSentLimit: r.notSentLimit,
    createdAt: r.createdAt,
    updatedAt: r.updatedAt,
  );
}

class UploadRunStore {
  UploadRunStore({
    required AppDatabase db,
    required ServerBindingRepository binding,
    required Clock clock,
  }) : _db = db,
       _binding = binding,
       _clock = clock;

  final AppDatabase _db;
  final ServerBindingRepository _binding;
  final Clock _clock;

  /// Stores a new run in state `preparing`, with a fresh v4 UUID, in one
  /// fenced transaction. The counts not given are unknown.
  Future<UploadRun> create(
    String bindingToken, {
    required String kind,
    required String label,
    String? rootPath,
    required bool autoImport,
    int? filesFound,
    int? bytesFound,
  }) => _binding.runFenced(bindingToken, () async {
    final now = _clock.nowUtcMs();
    final row = await _db
        .into(_db.uploadRuns)
        .insertReturning(
          UploadRunsCompanion.insert(
            runId: const Uuid().v4(),
            localBindingId: bindingToken,
            kind: kind,
            label: label,
            rootPath: Value(rootPath),
            autoImport: autoImport,
            state: UploadRunState.preparing,
            filesFound: Value(filesFound),
            bytesFound: Value(bytesFound),
            createdAt: now,
            updatedAt: now,
          ),
        );
    return UploadRun._fromRow(row);
  });

  /// The run of [runId] in this binding, or null.
  Future<UploadRun?> find(String bindingToken, String runId) async {
    final row =
        await (_db.select(_db.uploadRuns)..where(
              (t) =>
                  t.runId.equals(runId) & t.localBindingId.equals(bindingToken),
            ))
            .getSingleOrNull();
    return row == null ? null : UploadRun._fromRow(row);
  }

  /// Every run of this binding, oldest first.
  Future<List<UploadRun>> forBinding(String bindingToken) async => [
    for (final r
        in await (_db.select(_db.uploadRuns)
              ..where((t) => t.localBindingId.equals(bindingToken))
              ..orderBy([
                (t) => OrderingTerm.asc(t.createdAt),
                (t) => OrderingTerm.asc(t.runId),
              ]))
            .get())
      UploadRun._fromRow(r),
  ];

  /// Every run of this binding, oldest first, live: one typed read of
  /// `upload_runs` per change, emitted only when a stored row differs from
  /// the last emission (a folder run whose every file was skipped has no
  /// intent, so its row is the only signal).
  Stream<List<UploadRun>> watchForBinding(String bindingToken) =>
      (_db.select(_db.uploadRuns)
            ..where((t) => t.localBindingId.equals(bindingToken))
            ..orderBy([
              (t) => OrderingTerm.asc(t.createdAt),
              (t) => OrderingTerm.asc(t.runId),
            ]))
          .watch()
          .distinct(listEquals)
          .map((rows) => [for (final r in rows) UploadRun._fromRow(r)]);

  /// Writes the present values (an explicit `Value(null)` clears a count) and
  /// `updated_at` to the run, in one fenced transaction.
  Future<void> update(
    String bindingToken,
    String runId, {
    String? state,
    Value<int?> filesFound = const Value.absent(),
    Value<int?> bytesFound = const Value.absent(),
    Value<int?> filesPrepared = const Value.absent(),
    Value<int?> alreadyOnServer = const Value.absent(),
    Value<int?> leftOut = const Value.absent(),
    Value<int?> notSentLimit = const Value.absent(),
  }) => _binding.runFenced(bindingToken, () async {
    await (_db.update(_db.uploadRuns)..where(
          (t) => t.runId.equals(runId) & t.localBindingId.equals(bindingToken),
        ))
        .write(
          UploadRunsCompanion(
            state: state == null ? const Value.absent() : Value(state),
            filesFound: filesFound,
            bytesFound: bytesFound,
            filesPrepared: filesPrepared,
            alreadyOnServer: alreadyOnServer,
            leftOut: leftOut,
            notSentLimit: notSentLimit,
            updatedAt: Value(_clock.nowUtcMs()),
          ),
        );
  });

  /// Adds [files] to the run's `not_sent_limit`, in one fenced transaction.
  /// The count is null (unknown) until the first add: a null is read as 0
  /// there and only there.
  Future<void> addNotSentLimit(String bindingToken, String runId, int files) =>
      _binding.runFenced(bindingToken, () async {
        final run = await find(bindingToken, runId);
        if (run == null) return;
        await update(
          bindingToken,
          runId,
          notSentLimit: Value((run.notSentLimit ?? 0) + files),
        );
      });

  /// Counts [files] that the server refused for [code] as not sent in the run
  /// they are of, if any: only a refusal at the storage limit is counted.
  Future<void> countRefused(
    String bindingToken,
    String? runId,
    String code,
    int files,
  ) async {
    if (runId == null || files == 0 || code != storageLimitExceededCode) return;
    await addNotSentLimit(bindingToken, runId, files);
  }

  /// The states of an intent that is no longer unfinished: ended, done,
  /// `failed` or `rejected`. The one definition of "unfinished".
  static final finishedStates = {
    ...UploadStateGroup.ended.states,
    ...UploadStateGroup.done.states,
    UploadItemState.failed,
    UploadItemState.rejected,
  };

  /// Whether an intent in [state] is unfinished.
  static bool unfinished(UploadItemState state) =>
      !finishedStates.contains(state);

  /// Whether something is left for this device to do with an intent in
  /// [state]: it is unfinished and not held for review on the server (a file
  /// held for review waits for the person's review only, and keeps the run
  /// active for the polling).
  static bool leftToDo(UploadItemState state) =>
      unfinished(state) && !UploadStateGroup.reviewable.contains(state);

  /// Whether a run of this binding is active: one is
  /// `preparing`, or one of its intents is unfinished (not in an ended
  /// state, not `failed` or `rejected`), whatever the run's stored state. A
  /// `done` run is never active. A read, with no fence.
  Future<bool> anyActive(String bindingToken) async {
    final row = await _db
        .customSelect(
          activeSql,
          variables: [Variable<String>(bindingToken)],
          readsFrom: {_db.uploadRuns, _db.uploadIntents},
        )
        .getSingle();
    return row.read<int>('active') == 1;
  }

  /// The one statement behind [anyActive]: a run of the binding that is
  /// `preparing`, or is neither `done` nor waiting for its folder (which
  /// does nothing until a pick) and has an unfinished intent, which is
  /// found through `idx_upload_intents_run` (binding, run, state). The one
  /// variable is the binding token.
  static final String activeSql =
      '${_activeStatement(finishedStates)} AS active';

  /// Whether a run of this binding is active for the hidden Uploads page's
  /// poll: something can move without the person, so the run is `preparing`,
  /// or is neither `done` nor `needs_folder` and has a file that is neither
  /// finished, held for review, nor waiting to be picked again. So is a file
  /// of an unpacked ZIP in such a state: it is of no run, and its archive's
  /// run is `done` once the archive is unpacked. A read, with no fence.
  Future<bool> anyActiveWhileHidden(String bindingToken) async {
    final row = await _db
        .customSelect(
          hiddenActiveSql,
          variables: [Variable<String>(bindingToken)],
          readsFrom: {_db.uploadRuns, _db.uploadIntents},
        )
        .getSingle();
    return row.read<int>('active') == 1;
  }

  /// The one statement behind [anyActiveWhileHidden]: [activeSql] with the
  /// intents the person alone can move also left out, or a file of a ZIP in a
  /// state that is not left out.
  static final String hiddenActiveSql =
      '''
    ${_activeStatement(_leftOutWhileHidden)}
    OR EXISTS (
      SELECT 1 FROM upload_intents c
      WHERE c.local_binding_id = ?1
        AND c.last_state IN (${_sqlList(UploadItemState.values.toSet().difference(_leftOutWhileHidden))})
        AND c.parent_item_uuid IS NOT NULL
    ) AS active
  ''';

  static final _leftOutWhileHidden = {
    ...finishedStates,
    ...UploadStateGroup.reviewable.states,
    UploadItemState.needsReselect,
    UploadItemState.sourceChanged,
  };

  static String _sqlList(Set<UploadItemState> states) =>
      states.map((s) => "'${s.wireName}'").join(', ');

  /// Whether a run is active over the intent states not in [leftOut].
  static String _activeStatement(Set<UploadItemState> leftOut) =>
      '''
    SELECT EXISTS (
      SELECT 1 FROM upload_runs r
      WHERE r.local_binding_id = ?1
        AND (
          r.state = '${UploadRunState.preparing}'
          OR (
            r.state NOT IN (
              '${UploadRunState.done}', '${UploadRunState.needsFolder}'
            )
            AND EXISTS (
              SELECT 1 FROM upload_intents i
              WHERE i.local_binding_id = r.local_binding_id
                AND i.run_id = r.run_id
                AND i.last_state NOT IN (${_sqlList(leftOut)})
            )
          )
        )
    )
  ''';
}
