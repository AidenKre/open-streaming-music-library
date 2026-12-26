import 'dart:async';
import 'dart:developer' as developer;

import 'package:frontend/api/api_client.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/batch_edit.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/activity/unchanged_files_toast.dart';
import 'package:frontend/services/background/backoff_schedule.dart';
import 'package:frontend/services/background/single_flight_runner.dart';
import 'package:frontend/services/batch_edit_sender.dart';
import 'package:frontend/services/edit_refusals.dart';
import 'package:frontend/services/edit_sync_mutex.dart';
import 'package:riverpod/riverpod.dart';

/// What the server last said of the batches this app asks about, by batch id.
final class FollowedBatchEdits extends ValueEqual {
  FollowedBatchEdits({
    Map<String, double> progress = const {},
    Map<String, int> filesLeft = const {},
  }) : progress = Map.unmodifiable(progress),
       filesLeft = Map.unmodifiable(filesLeft);

  /// 0 to 1, of those that run in the background. One the server has not
  /// answered for yet is left out.
  final Map<String, double> progress;

  /// How many files the server has still to write for each saved one.
  final Map<String, int> filesLeft;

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
/// them. The files left are known in memory only; the database keeps which
/// files stayed unchanged until the person is told.
class BatchEditFollower {
  BatchEditFollower({
    required this.sender,
    required this.onVerifiedConnection,
    required this.onOutOfTheWay,
    required Timer Function(Duration, void Function()) timer,
  }) {
    _runner = SingleFlightRunner(
      name: 'batch-edits',
      pass: _pass,
      backoff: BackoffSchedule(),
      timer: timer,
    );
  }

  /// The time between two questions while a batch runs.
  static const _batchInterval = Duration(seconds: 5);

  /// The time between two questions about the files of a saved batch. Longer,
  /// since each answer lists every track of the batch; and it doubles, up to
  /// [_maxFilesInterval], while no file was written, since one that the server
  /// could not write may wait for its next start.
  static const _filesInterval = Duration(seconds: 30);
  static const _maxFilesInterval = Duration(minutes: 30);

  /// The reason of a pass that asks about files before their time.
  static const _askReason = 'ask';

  /// Records how a batch ended.
  final BatchEditSender sender;

  /// Runs its argument with the token of the verified connection, once there
  /// is one. Does nothing offline.
  final Future<void> Function(Future<void> Function(String token))
  onVerifiedConnection;

  /// A batch has ended, and it or the edits behind it may be sent.
  final void Function() onOutOfTheWay;

  late final SingleFlightRunner _runner;

  /// When the files of each saved batch are asked about again: the time between
  /// two questions, and how much of it is left. A batch that is not in it is
  /// asked about at once.
  final _filesWaits = <String, ({Duration interval, Duration left})>{};

  /// The time after which the next pass was to run by itself.
  Duration? _rerunAfter;

  FollowedBatchEdits get _told => sender.ref.read(followedBatchEditsProvider);

  void _tell({Map<String, double>? progress, Map<String, int>? filesLeft}) {
    sender.ref
        .read(followedBatchEditsProvider.notifier)
        .set(
          FollowedBatchEdits(
            progress: progress ?? _told.progress,
            filesLeft: filesLeft ?? _told.filesLeft,
          ),
        );
  }

  /// Asks now about the batches that run, and about files whose time has come.
  void wake() => _runner.request('wake', bypassBackoff: true);

  /// Asks now, about files left too, and completes with the answers.
  Future<void> ask() {
    _runner.request(_askReason, bypassBackoff: true);
    return _runner.whenIdle();
  }

  /// The batch [batchId], which was to change files, is saved, as [saved]
  /// tells. While files are left, asks about them when their time has come.
  void followFiles(String batchId, BatchEditSaved saved) {
    unawaited(_tellUnchanged());
    _tellFiles(batchId, saved.filesLeft);
    if (saved.filesLeft > 0) wake();
  }

  Future<void> quiesce() => _runner.quiesce();

  Future<PassOutcome> _pass(Set<String> reasons) async {
    _countDownFilesWaits(reasons);
    await _tellUnchanged();
    PassOutcome outcome = const PassDone();
    await onVerifiedConnection((token) async {
      // For when the server turns out to be another one.
      outcome = const PassFailed(BackoffReason.transient);
      outcome = await _askAboutAll(
        token,
        isAsked: reasons.contains(_askReason),
      );
    });
    return outcome;
  }

  void _countDownFilesWaits(Set<String> reasons) {
    // Without a reason the time since the last pass is up. How much of it has
    // passed for another pass is not known, and does not count.
    final passed = reasons.isEmpty ? _rerunAfter : null;
    _rerunAfter = null;
    _filesWaits.updateAll(
      (_, wait) => (
        interval: wait.interval,
        left: wait.left - (passed ?? Duration.zero),
      ),
    );
  }

  Duration _filesWaitOf(String batchId) =>
      _filesWaits[batchId]?.left ?? Duration.zero;

  /// With [isAsked], the files of every saved batch are asked about now.
  Future<PassOutcome> _askAboutAll(
    String token, {
    required bool isAsked,
  }) async {
    const again = PassFailed(BackoffReason.transient);
    var isRunning = false;
    var isUnread = false;
    final filesDue = [
      for (final batchId in _told.filesLeft.keys)
        if (isAsked || _filesWaitOf(batchId) <= Duration.zero) batchId,
    ];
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
    for (final batchId in filesDue) {
      if (!sender.mayAsk(token)) return again;
      switch (await _read(() => _filesLeftOf(batchId))) {
        case null:
          isUnread = true;
        case final left:
          _tellFiles(batchId, left);
      }
    }
    if (isUnread) return again;
    final filesWaits = _told.filesLeft.keys.map(_filesWaitOf).toList()..sort();
    _rerunAfter = isRunning ? _batchInterval : filesWaits.firstOrNull;
    return PassDone(rerunAfter: _rerunAfter);
  }

  /// How many files of the saved batch [batchId] are still to be written; 0
  /// for one the server knows nothing of any more.
  Future<int> _filesLeftOf(String batchId) async {
    try {
      return switch (await sender.api.batchEditStatus(batchId)) {
        BatchEditSaved(:final filesLeft) => filesLeft,
        final status => throw FormatException('not saved: $status'),
      };
    } on ApiException catch (e) {
      if (!isUnknownBatch(e)) rethrow;
      return 0;
    }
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
    final BatchEditStatus answer;
    try {
      answer = await sender.api.batchEditStatus(batchId);
    } on ApiException catch (e) {
      if (!isUnknownBatch(e)) rethrow;
      return _endRefused(batch, e, token);
    }
    switch (answer) {
      case BatchEditRunning(:final progress):
        _tell(progress: {..._told.progress, batchId: ?progress});
        return false;
      case BatchEditRefused(:final error):
        return _endRefused(batch, error, token);
      case BatchEditSaved():
        await sender.recordSaved(batch.entryId, answer, token);
        _tellEnded(batchId);
        if (batch.writeMode == EditWriteMode.dbAndMaster) {
          await _tellUnchanged();
          _tellFiles(batchId, answer.filesLeft);
        }
        onOutOfTheWay();
        return true;
    }
  }

  /// Records that [batch] ended with [error] and nothing of it was saved.
  Future<bool> _endRefused(
    SentBatch batch,
    ApiException error,
    String token,
  ) async {
    final outcome = await sender.recordRefusal(
      batch,
      error,
      token,
      maybeSaved: false,
    );
    _tellEnded(batch.batchId);
    if (outcome != RefusedBatch.waits) onOutOfTheWay();
    return true;
  }

  void _tellEnded(String batchId) =>
      _tell(progress: {..._told.progress}..remove(batchId));

  final _telling = AsyncMutex();

  /// Tells of the files that saved batches were to change and never will.
  Future<void> _tellUnchanged() => _telling.run(() async {
    for (final notice in await sender.db.noticesToTell()) {
      if (!sender.ref.mounted) return;
      await sender.ref.read(unchangedFilesToastProvider)(
        notice.unwritten,
        stillToWrite: notice.stillToWrite,
      );
      if (!sender.ref.mounted) return;
      await sender.db.dropNotice(notice.batchId);
    }
  });

  void _tellFiles(String batchId, int left) {
    final before = _told.filesLeft[batchId];
    if (left == 0) {
      _filesWaits.remove(batchId);
      _tell(filesLeft: {..._told.filesLeft}..remove(batchId));
      return;
    }
    final wait = _filesWaits[batchId];
    var interval = _filesInterval;
    if (wait != null && before != null && left >= before) {
      // A question before its time says nothing of how long none was written.
      final next = wait.left > Duration.zero
          ? wait.interval
          : wait.interval * 2;
      interval = next > _maxFilesInterval ? _maxFilesInterval : next;
    }
    _filesWaits[batchId] = (interval: interval, left: interval);
    _tell(filesLeft: {..._told.filesLeft, batchId: left});
  }
}
