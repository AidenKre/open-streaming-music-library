import 'dart:async';
import 'dart:developer' as developer;

import 'package:frontend/api/api_client.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/batch_edit.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/background/backoff_schedule.dart';
import 'package:frontend/services/background/single_flight_runner.dart';
import 'package:frontend/services/batch_edit_sender.dart';
import 'package:riverpod/riverpod.dart';

/// What the server last said of the batches this app asks about, by batch id.
final class FollowedBatchEdits extends ValueEqual {
  FollowedBatchEdits({
    Map<String, double> progress = const {},
    Map<String, int?> filesLeft = const {},
  }) : progress = Map.unmodifiable(progress),
       filesLeft = Map.unmodifiable(filesLeft);

  /// 0 to 1, of those that run in the background. One the server has not
  /// answered for yet is left out.
  final Map<String, double> progress;

  /// How many files the server has still to write for each saved one; null
  /// until it has said.
  final Map<String, int?> filesLeft;

  @override
  List<Object?> get fields => [progress, filesLeft];
}

class FollowedBatchEditsNotifier extends Notifier<FollowedBatchEdits> {
  @override
  FollowedBatchEdits build() => FollowedBatchEdits();

  void set(FollowedBatchEdits value) => state = value;
}

final followedBatchEditsProvider =
    NotifierProvider<FollowedBatchEditsNotifier, FollowedBatchEdits>(
      FollowedBatchEditsNotifier.new,
    );

/// Asks about the batches the server saves in the background until each has
/// ended, and about the files of saved ones until none is left. Offline it
/// stops, and [ask] or [wake] starts it again.
///
/// The queue holds the batches, so a restart of the app goes on asking about
/// them. The files left are known in memory only.
class BatchEditFollower {
  BatchEditFollower({
    required this.sender,
    required this.onVerifiedConnection,
    required this.onOutOfTheWay,
    required Timer Function(Duration, void Function()) timer,
  }) {
    _runner = SingleFlightRunner(
      name: 'batch-edits',
      pass: (_) => _pass(),
      backoff: BackoffSchedule(),
      timer: timer,
    );
  }

  /// The time between two questions while a batch runs.
  static const _batchInterval = Duration(seconds: 5);

  /// The time between two questions while only files are left. Longer, since
  /// each answer lists every track of the batch, and a file the server could
  /// not write waits for its next start.
  static const _filesInterval = Duration(seconds: 30);

  /// Records how a batch ended.
  final BatchEditSender sender;

  /// Runs its argument with the token of the verified connection, once there
  /// is one. Does nothing offline.
  final Future<void> Function(Future<void> Function(String token))
  onVerifiedConnection;

  /// A batch has ended, and it or the edits behind it may be sent.
  final void Function() onOutOfTheWay;

  late final SingleFlightRunner _runner;

  FollowedBatchEdits get _told => sender.ref.read(followedBatchEditsProvider);

  void _tell({Map<String, double>? progress, Map<String, int?>? filesLeft}) {
    sender.ref
        .read(followedBatchEditsProvider.notifier)
        .set(
          FollowedBatchEdits(
            progress: progress ?? _told.progress,
            filesLeft: filesLeft ?? _told.filesLeft,
          ),
        );
  }

  /// Asks now.
  void wake() => _runner.request('wake', bypassBackoff: true);

  /// Asks now, and completes with the answers.
  Future<void> ask() {
    wake();
    return _runner.whenIdle();
  }

  /// Asks how many files of the saved batch [batchId] are left.
  void askForFiles(String batchId) {
    _tell(filesLeft: {..._told.filesLeft, batchId: null});
    wake();
  }

  Future<void> quiesce() => _runner.quiesce();

  Future<PassOutcome> _pass() async {
    PassOutcome outcome = const PassDone();
    await onVerifiedConnection((token) async {
      // For when the server turns out to be another one.
      outcome = const PassFailed(BackoffReason.transient);
      outcome = await _askAboutAll(token);
    });
    return outcome;
  }

  Future<PassOutcome> _askAboutAll(String token) async {
    const again = PassFailed(BackoffReason.transient);
    var isRunning = false;
    var isUnread = false;
    final withFilesLeft = _told.filesLeft.keys;
    final sent = await sender.binding.runFenced(token, sender.db.sentBatches);
    for (final batch in sent) {
      if (!sender.mayAsk(token)) return again;
      switch (await _read(() => _askAbout(batch, token))) {
        case null:
          isUnread = true;
        case final hasEnded:
          isRunning = isRunning || !hasEnded;
      }
    }
    for (final batchId in withFilesLeft) {
      if (!sender.mayAsk(token)) return again;
      final answer = await _read(() => sender.api.batchEditStatus(batchId));
      if (answer case BatchEditSaved(:final filesLeft?)) {
        _tellFiles(batchId, filesLeft);
      } else {
        isUnread = true;
      }
    }
    if (isUnread) return again;
    return PassDone(
      rerunAfter: isRunning
          ? _batchInterval
          : _told.filesLeft.isEmpty
          ? null
          : _filesInterval,
    );
  }

  /// What [question] gives; null when the answer says nothing of the batch, so
  /// that the others are still asked about.
  Future<T?> _read<T extends Object>(Future<T> Function() question) async {
    try {
      return await question();
    } on NetworkException {
      rethrow;
    } on ServerInstanceChangedException {
      rethrow;
    } on BindingFencedException {
      rethrow;
    } catch (e) {
      developer.log('batch status not read: $e', name: 'BatchEditFollower');
      return null;
    }
  }

  /// Whether [batch] has ended.
  Future<bool> _askAbout(SentBatch batch, String token) async {
    final batchId = batch.batchId;
    final BatchEditAnswer answer;
    try {
      answer = await sender.api.batchEditStatus(batchId);
    } on ApiException catch (e) {
      if (!_isRefusal(e)) rethrow;
      final outcome = await sender.recordRefusal(
        batch,
        e,
        token,
        maybeSaved: false,
      );
      _tellEnded(batchId);
      if (outcome != RefusedBatch.waits) onOutOfTheWay();
      return true;
    }
    switch (answer) {
      case BatchEditRunning(:final progress):
        _tell(progress: {..._told.progress, batchId: ?progress});
        return false;
      case BatchEditSaved(:final filesLeft):
        await sender.recordSaved(batch.entryId, answer, token);
        _tellEnded(batchId);
        if (filesLeft != null) _tellFiles(batchId, filesLeft);
        onOutOfTheWay();
        return true;
    }
  }

  void _tellEnded(String batchId) =>
      _tell(progress: {..._told.progress}..remove(batchId));

  void _tellFiles(String batchId, int left) => _tell(
    filesLeft: left == 0
        ? ({..._told.filesLeft}..remove(batchId))
        : {..._told.filesLeft, batchId: left},
  );

  /// Whether [e] is how the server ended the batch. Any other answer, such as
  /// a proxy's or that of a busy database, is about the question alone.
  static bool _isRefusal(ApiException e) =>
      (e.details != null || e.hasStringDetail) &&
      !const {401, 403, 408, 429}.contains(e.statusCode) &&
      e.errorCode != databaseBusyCode;
}
