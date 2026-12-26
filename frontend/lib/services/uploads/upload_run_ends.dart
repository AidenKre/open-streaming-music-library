import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:frontend/services/uploads/upload_run_store.dart';

/// Writes how upload runs end: their preparation, their last file, and a stop
/// at the storage limit.
class UploadRunEnds {
  UploadRunEnds({
    required UploadIntentStore intents,
    required UploadRunStore runs,
    required ServerBindingRepository binding,
    required bool Function() isClosed,
    required bool Function(String runId) isCancelled,
    required bool Function(String runId) isLimited,
    required void Function() requestPass,
    required void Function() onRunDone,
  }) : _intents = intents,
       _runs = runs,
       _binding = binding,
       _isClosed = isClosed,
       _isCancelled = isCancelled,
       _isLimited = isLimited,
       _requestPass = requestPass,
       _onRunDone = onRunDone;

  final UploadIntentStore _intents;
  final UploadRunStore _runs;
  final ServerBindingRepository _binding;
  final bool Function() _isClosed;

  /// Whether the person cancelled the run in this scope.
  final bool Function(String runId) _isCancelled;

  /// Whether the run was stopped at the storage limit in this scope.
  final bool Function(String runId) _isLimited;
  final void Function() _requestPass;
  final void Function() _onRunDone;

  /// The runs whose preparation is over but whose end could not be written,
  /// each with its sign-in.
  final _owed = <String, String>{};

  /// The hashing of the run ended: it is `sending` while one of its intents
  /// is unfinished, else `done`. A run stopped meanwhile is left as it is.
  /// When this throws, [endOwed] of the next pass writes it.
  Future<void> endPreparation(String token, String runId) async {
    try {
      final open = (await _intents.forRun(
        token,
        runId,
      )).any((i) => UploadRunStore.unfinished(i.state));
      if (!_isClosed() && !_isCancelled(runId) && !_isLimited(runId)) {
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

  /// Ends each run still `preparing` whose [endPreparation] threw.
  Future<void> endOwed() async {
    for (final MapEntry(key: runId, value: token) in {..._owed}.entries) {
      final run = await _runs.find(token, runId);
      if (run?.state == UploadRunState.preparing) {
        await endPreparation(token, runId);
      } else {
        _owed.remove(runId);
      }
    }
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
  /// already stopped, or whose preparation broke off, keeps its state. A run
  /// the person cancelled is left alone.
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
        run.state == UploadRunState.cancelled && !_isCancelled(runId);
    final stops =
        run.state == UploadRunState.preparing ||
        run.state == UploadRunState.sending;
    if (!stops && !brokeOff && run.state != UploadRunState.stoppedAtLimit) {
      return;
    }
    final dropped = await _intents.dropUnallocated(token, runId);
    await _intents.dropRefusedAtLimit(token, runId);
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
}
