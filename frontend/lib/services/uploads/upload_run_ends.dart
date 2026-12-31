import 'dart:developer' as developer;
import 'dart:math';

import 'package:drift/drift.dart' show Value;
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:frontend/services/uploads/upload_run_store.dart';
import 'package:frontend/services/uploads/upload_types.dart';
import 'package:frontend/services/uploads/uploads_overview.dart';

/// Writes how upload runs end: their preparation, their last file, and a stop
/// at the storage limit, which a run whose folder is picked again leaves.
class UploadRunEnds {
  UploadRunEnds({
    required UploadIntentStore intents,
    required UploadRunStore runs,
    required ServerBindingRepository binding,
    required bool Function(String runId) isStopped,
    required bool Function(String runId) isCancelled,
    required void Function() requestPass,
    required void Function() onRunDone,
  }) : _intents = intents,
       _runs = runs,
       _binding = binding,
       _isStopped = isStopped,
       _isCancelled = isCancelled,
       _requestPass = requestPass,
       _onRunDone = onRunDone;

  final UploadIntentStore _intents;
  final UploadRunStore _runs;
  final ServerBindingRepository _binding;

  /// Whether the run's preparation was stopped: by the app closing, by Cancel
  /// or at the storage limit.
  final bool Function(String runId) _isStopped;

  /// Whether the person cancelled the run in this scope.
  final bool Function(String runId) _isCancelled;
  final void Function() _requestPass;
  final void Function() _onRunDone;

  /// The runs whose preparation is over but whose end could not be written,
  /// each with its sign-in.
  final _owed = <String, String>{};

  /// The runs that broke off and whose new state could not be written, each
  /// with its sign-in.
  final _brokenOff = <String, String>{};

  /// The hashing of the run ended: it is `sending` while one of its intents
  /// is unfinished, else `done`. A run stopped meanwhile is left as it is.
  /// When this throws, [endOwed] of the next pass writes it.
  Future<void> endPreparation(String token, String runId) async {
    try {
      final open = (await _intents.forRun(
        token,
        runId,
      )).any((i) => UploadRunStore.unfinished(i.state));
      if (!_isStopped(runId)) {
        await _runs.update(
          token,
          runId,
          state: open ? UploadRunState.sending : UploadRunState.done,
        );
      }
      _owed.remove(runId);
    } on BindingFencedException {
      _owed.remove(runId);
      rethrow;
    } catch (_) {
      _owed[runId] = token;
      _requestPass();
      rethrow;
    }
  }

  /// The preparation of [run] broke off. A folder waits to be picked again,
  /// which continues it; a selection, which is held in memory only, is
  /// cancelled, and its stored files are still sent. A run stopped meanwhile
  /// is left as its stop leaves it. Never throws: what could not be written is
  /// written by [endOwed] of the next pass.
  Future<void> preparationBrokeOff(String token, UploadRun run) async {
    try {
      await _writeBrokenOff(token, run);
    } catch (e) {
      developer.log('${e.runtimeType}', name: 'UploadRunEnds');
    }
  }

  Future<void> _writeBrokenOff(String token, UploadRun run) async {
    try {
      if (!_isStopped(run.runId)) {
        await _runs.update(
          token,
          run.runId,
          state: run.kind == UploadRunKind.folder
              ? UploadRunState.needsFolder
              : UploadRunState.cancelled,
        );
      }
      _brokenOff.remove(run.runId);
    } on BindingFencedException {
      _brokenOff.remove(run.runId);
      rethrow;
    } catch (_) {
      _brokenOff[run.runId] = token;
      _requestPass();
      rethrow;
    }
  }

  /// Ends each run still `preparing` whose [endPreparation] threw or whose
  /// state [preparationBrokeOff] could not write.
  Future<void> endOwed() async {
    for (final (owed, write) in [
      (
        _owed,
        (String token, UploadRun run) => endPreparation(token, run.runId),
      ),
      (_brokenOff, _writeBrokenOff),
    ]) {
      for (final MapEntry(key: runId, value: token) in {...owed}.entries) {
        final run = await _runs.find(token, runId);
        if (run != null && run.state == UploadRunState.preparing) {
          await write(token, run);
        } else {
          owed.remove(runId);
        }
      }
    }
  }

  /// [run], whose files are [byState], waits for its folder. A stop at the
  /// storage limit deleted files it had prepared, which the folder brings
  /// again: they are not prepared now.
  Future<void> awaitFolder(
    String token,
    UploadRun run,
    Map<UploadItemState, int> byState,
  ) {
    final held = UploadRunSummary(run, byState).heldFiles;
    final prepared = run.filesPrepared;
    return _runs.update(
      token,
      run.runId,
      state: UploadRunState.needsFolder,
      filesPrepared:
          run.state == UploadRunState.stoppedAtLimit && prepared != null
          ? Value(min(prepared, held))
          : const Value.absent(),
    );
  }

  /// A `sending` run with no unfinished intent left is `done`.
  Future<void> settle(String token) async {
    final sending = [
      for (final r in await _runs.forBinding(token))
        if (r.state == UploadRunState.sending) r.runId,
    ];
    if (sending.isEmpty) return;
    final counts = await _intents.runCounts(token);
    for (final runId in sending) {
      final states = (counts[runId] ?? const {}).keys;
      if (states.any(UploadRunStore.unfinished) || _isCancelled(runId)) {
        continue;
      }
      await _runs.update(token, runId, state: UploadRunState.done);
      _onRunDone();
    }
  }

  /// Writes a stop at the storage limit in one transaction, with
  /// [writeRefused] when given: the run's batches never sent and the refused
  /// files are deleted and counted as not sent. A run that was preparing or
  /// sending is `stopped_at_limit`, and its files not prepared count too; one
  /// already stopped, or whose preparation broke off, keeps its state. One that
  /// waits for its folder has none of the deleted files prepared any more. A
  /// run the person cancelled is left alone.
  Future<void> stopAtLimit(
    String token,
    String runId,
    int refusedFiles,
    Future<void> Function()? writeRefused,
  ) => _binding.runFenced(token, () async {
    if (writeRefused != null) await writeRefused();
    final run = await _runs.find(token, runId);
    if (run == null) return;
    final brokeOff =
        const {
          UploadRunState.needsFolder,
          UploadRunState.cancelled,
        }.contains(run.state) &&
        !_isCancelled(runId);
    final stops =
        run.state == UploadRunState.preparing ||
        run.state == UploadRunState.sending;
    if (!stops && !brokeOff && run.state != UploadRunState.stoppedAtLimit) {
      return;
    }
    final dropped = await _dropUnsent(token, run);
    final found = run.filesFound;
    final unprepared = !stops || found == null
        ? 0
        : (found - (run.filesPrepared ?? 0)).clamp(0, found);
    final notSent = refusedFiles + dropped + unprepared;
    if (stops || notSent > 0) {
      await _runs.addNotSentLimit(token, runId, notSent);
    }
    if (stops) {
      await _runs.update(token, runId, state: UploadRunState.stoppedAtLimit);
    }
  });

  /// Deletes the refused files of [run] and those never sent; how many of the
  /// latter there were. A folder that is picked again prepares them anew.
  Future<int> _dropUnsent(String token, UploadRun run) async {
    final dropped = await _intents.dropUnallocated(token, run.runId);
    final refused = await _intents.dropRefusedAtLimit(token, run.runId);
    if (run.state == UploadRunState.needsFolder) {
      final left = (run.filesPrepared ?? 0) - dropped - refused;
      await _runs.update(token, run.runId, filesPrepared: Value(max(0, left)));
    }
    return dropped;
  }

  /// The folder of a run that waited for it was picked again and holds
  /// [filesFound]: the run is `preparing`. The files that a stop at the storage
  /// limit deleted are tried again, so they no longer count as not sent; a
  /// refused file that still has its row is not, and counts.
  Future<void> continueWithFolder(
    String token,
    String runId, {
    required int filesFound,
    required int bytesFound,
  }) => _binding.runFenced(token, () async {
    final refused = await _intents.forRun(
      token,
      runId,
      states: const {UploadItemState.rejected, UploadItemState.failed},
    );
    final overLimit = refused
        .where((i) => i.lastErrorCode == storageLimitExceededCode)
        .length;
    await _runs.update(
      token,
      runId,
      state: UploadRunState.preparing,
      filesFound: Value(filesFound),
      bytesFound: Value(bytesFound),
      notSentLimit: Value(overLimit == 0 ? null : overLimit),
    );
  });
}
