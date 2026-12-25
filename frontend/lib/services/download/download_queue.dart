import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/services/quality_presets.dart';

/// Lifecycle state of a [DownloadJob], modelled as a sealed hierarchy so the
/// state-only fields (`progress`, `errorMessage`, `fileSizeBytes`) live on the
/// variants they belong to.
sealed class DownloadStatus {
  const DownloadStatus();
}

class Queued extends DownloadStatus {
  const Queued();
}

class Active extends DownloadStatus {
  final double progress; // 0.0..1.0
  const Active({this.progress = 0.0});

  /// How much of the download has come, above 0 and at most 1. Null until some
  /// has: a job starts at 0 before anything is known.
  double? get knownProgress => progress > 0 ? math.min(progress, 1) : null;
}

class Completed extends DownloadStatus {
  final int sizeBytes;
  const Completed({required this.sizeBytes});
}

/// Shown for a failed download when the server gave no sentence of its own.
/// The failure's own text stays on [Failed.message].
const downloadJobFailedMessage = "Couldn't download this track.";

class Failed extends DownloadStatus {
  final String message;

  /// The server's own sentence for a final refusal, shown as it is; null
  /// for every other failure. In memory only, like [message].
  final String? serverSentence;

  /// The server said that another try cannot help, with or without a
  /// [serverSentence].
  final bool isFinal;
  const Failed({
    required this.message,
    this.serverSentence,
    this.isFinal = false,
  });

  /// Whether another try could go better.
  bool get canRetry => !isFinal;
}

/// Snapshot of one download as exposed to the UI. The job IS the track —
/// users can have at most one in-flight download per uuid.
@immutable
class DownloadJob {
  /// The track as it was when the job was made.
  final TrackUI track;
  final String quality;
  final DownloadStatus status;
  // When non-null, this job is a "replace" of an existing download at the
  // given path. The downloader writes the replacement to a distinct file and
  // only swaps it in (and deletes the old file) after the new copy has been
  // fully written and the DB updated atomically. If the replacement fails or
  // is cancelled, the old file and the DB row stay untouched.
  final String? replacesFilePath;
  // Set when "original" was asked for a codec this device can't decode
  // (its user-facing name): the job downloads [quality] (AAC) instead.
  final String? unsupportedCodec;

  const DownloadJob({
    required this.track,
    required this.quality,
    required this.status,
    this.replacesFilePath,
    this.unsupportedCodec,
  });

  String get uuidId => track.uuidId;

  bool get isQueued => status is Queued;
  bool get isActive => status is Active;
  bool get isCompleted => status is Completed;
  bool get isFailed => status is Failed;

  /// Whether the job has ended, well or not.
  bool get isFinished => switch (status) {
    Queued() || Active() => false,
    Completed() || Failed() => true,
  };

  /// Whether the job has not ended.
  bool get isPending => !isFinished;

  /// The quality that was asked for: Original when the job fell back from it
  /// because of [unsupportedCodec], else [quality].
  String get requestedQuality =>
      unsupportedCodec == null ? quality : originalQuality;

  /// About how much the download takes; null while a value it needs is not
  /// known.
  int? get expectedBytes => expectedDownloadBytes(
    quality: quality,
    duration: track.duration,
    masterSizeBytes: track.masterSizeBytes,
    masterCodec: track.codec,
    masterBitrateKbps: track.bitrateKbps,
  );

  DownloadJob withStatus(DownloadStatus status) => DownloadJob(
    track: track,
    quality: quality,
    status: status,
    replacesFilePath: replacesFilePath,
    unsupportedCodec: unsupportedCodec,
  );
}

/// In-memory list of jobs partitioned by state. Completed jobs stay for the
/// session, until an app restart or an explicit "clear".
@immutable
class DownloadQueueState {
  final List<DownloadJob> jobs;
  const DownloadQueueState({this.jobs = const []});

  Iterable<DownloadJob> get active => jobs.where((j) => j.isActive);
  Iterable<DownloadJob> get queued => jobs.where((j) => j.isQueued);
  Iterable<DownloadJob> get finished => jobs.where((j) => j.isFinished);

  /// True iff [uuidId] has a queued or active (not yet finished) job.
  bool isPending(String uuidId) =>
      jobs.any((j) => j.uuidId == uuidId && j.isPending);
}

/// Owns the in-memory list of [DownloadJob]s and notifies listeners on every
/// mutation. The queue is mutation-only — actual file work happens in
/// [TrackDownloader], and the worker pool reads/writes here through the
/// `markJob*` helpers and [findFirstQueuedIndex].
class DownloadQueue extends ChangeNotifier {
  DownloadQueueState _state = const DownloadQueueState();
  bool _disposed = false;

  DownloadQueueState get state => _state;

  /// Appends [additions] to the queue. Caller is responsible for filtering
  /// duplicates / already-downloaded tracks before calling.
  void addAll(List<DownloadJob> additions) {
    if (_disposed) return;
    if (additions.isEmpty) return;
    _state = DownloadQueueState(jobs: [..._state.jobs, ...additions]);
    notifyListeners();
  }

  /// Puts each of [updated] at the place of the queued job of its track, in one
  /// change of the list. One whose track has no queued job is left out.
  void replaceQueued(List<DownloadJob> updated) {
    if (_disposed || updated.isEmpty) return;
    final byUuid = {for (final job in updated) job.uuidId: job};
    _state = DownloadQueueState(
      jobs: [
        for (final job in _state.jobs)
          job.isQueued ? byUuid[job.uuidId] ?? job : job,
      ],
    );
    notifyListeners();
  }

  /// Replaces the job at [index] with [updated]. Used by the worker pool to
  /// transition Queued → Active → Completed/Failed and to push progress
  /// updates.
  void markJob(int index, DownloadJob updated) {
    if (_disposed || index < 0 || index >= _state.jobs.length) return;
    final next = [..._state.jobs];
    next[index] = updated;
    _state = DownloadQueueState(jobs: next);
    notifyListeners();
  }

  /// Convenience for the common pattern of mutating a job by uuid. No-ops if
  /// the uuid isn't currently in the queue (e.g. it was cleared by reset).
  void markJobByUuid(
    String uuidId,
    DownloadJob Function(DownloadJob) fn, {
    bool Function(DownloadJob job)? where,
  }) {
    if (_disposed) return;
    final idx = _state.jobs.indexWhere(
      (j) => j.uuidId == uuidId && (where == null || where(j)),
    );
    if (idx < 0) return;
    markJob(idx, fn(_state.jobs[idx]));
  }

  /// Returns the index of the first queued job, or -1 if none. Used by the
  /// worker pool to pick the next job to dispatch. A disposed queue offers
  /// none: it refuses the Queued → Active transition ([markJob] is a no-op),
  /// so a job it offered would be dispatched again without end.
  int findFirstQueuedIndex() =>
      _disposed ? -1 : _state.jobs.indexWhere((j) => j.isQueued);

  /// Returns the job at [index]. Caller must check the index is valid.
  DownloadJob jobAt(int index) => _state.jobs[index];

  /// Drops the failed/completed history. Active and queued jobs are kept.
  void clearFinished() {
    if (_disposed) return;
    final remaining = _state.jobs
        .where((j) => j.isPending)
        .toList(growable: false);
    _state = DownloadQueueState(jobs: remaining);
    notifyListeners();
  }

  /// Cancels a queued job. A download in progress is cancelled through the
  /// worker pool (`WorkerPool.cancelActive`).
  void cancelQueued(String uuidId) => cancelQueuedJobs([uuidId]);

  /// Cancels those of [uuidIds] that are queued, in one change of the list.
  /// The other jobs stay as they are.
  void cancelQueuedJobs(Iterable<String> uuidIds) {
    final ids = uuidIds.toSet();
    _removeWhere((job) => job.isQueued && ids.contains(job.uuidId));
  }

  /// Takes the jobs that [isGone] picks off the list, in one change of it; no
  /// change when there are none.
  void _removeWhere(bool Function(DownloadJob job) isGone) {
    if (_disposed) return;
    final left = [
      for (final job in _state.jobs)
        if (!isGone(job)) job,
    ];
    if (left.length == _state.jobs.length) return;
    _state = DownloadQueueState(jobs: left);
    notifyListeners();
  }

  /// Removes the job with [uuidId] regardless of its state. Used by the
  /// worker pool's fence path so a deleted track stops occupying a UI row
  /// (and a queue slot) the instant the fence engages. No-op if the uuid
  /// isn't in the queue.
  void removeJob(String uuidId) => _removeWhere((job) => job.uuidId == uuidId);

  /// Drops completed/failed history for uuids that are about to be queued
  /// again. The queue is keyed by uuid for worker updates, so keeping old
  /// finished rows alongside a new active row would make first-match updates
  /// mutate the stale job instead of the live one.
  void removeFinishedJobsForUuids(Iterable<String> uuidIds) {
    final ids = uuidIds.toSet();
    _removeWhere((job) => job.isFinished && ids.contains(job.uuidId));
  }

  /// Clears the queue entirely. Used by the worker pool when resetting.
  void clearAll() {
    if (_disposed) return;
    _state = const DownloadQueueState();
    notifyListeners();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    super.dispose();
  }
}
