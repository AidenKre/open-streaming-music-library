import 'dart:async';
import 'dart:developer' as developer;

import 'package:frontend/models/byte_text.dart';
import 'package:frontend/services/download/bounded_wait.dart';
import 'package:frontend/services/download/download_queue.dart';
import 'package:frontend/services/download/track_downloader.dart';

/// Schedules up to [maxConcurrent] in-flight [TrackDownloader.download] calls,
/// pulls the next queued [DownloadJob] from the [DownloadQueue] when slots
/// free, and updates the queue based on each download's outcome.
///
/// Owns the **reset generation**: a counter incremented on every [reset] so
/// in-flight workers can detect a wipe via the `generationCheck` callback
/// they hand to the downloader. Workers that finish after a reset short-
/// circuit their queue updates so a fresh queue isn't polluted by stale
/// results.
class WorkerPool {
  WorkerPool({
    required DownloadQueue queue,
    required TrackDownloader downloader,
    required bool Function() isOffline,
    required void Function() onCompleted,
    Duration resetWorkerWait = resetWorkerWaitBound,
    StartTimer timer = Timer.new,
    void Function(String uuid)? onWorkerFinished,
  }) : _queue = queue,
       _downloader = downloader,
       _isOffline = isOffline,
       _onCompleted = onCompleted,
       _resetWorkerWait = resetWorkerWait,
       _timer = timer,
       _onWorkerFinished = onWorkerFinished;

  static const int maxConcurrent = 4;

  /// How long [reset] waits for cancelled workers before abandoning the ones
  /// that have not finished (a hung disk or DB write must not hold a log-out
  /// or server switch forever).
  static const Duration resetWorkerWaitBound = Duration(seconds: 5);
  final Duration _resetWorkerWait;

  /// How long a delete fence waits for the workers it cancelled.
  static const Duration deleteWorkerWaitBound = Duration(seconds: 5);

  /// Arms the bound on the wait for cancelled workers. Test seam:
  /// `Timer.new` in the app.
  final StartTimer _timer;

  /// Test seam (null in the app): told when any worker for the uuid
  /// finishes, an abandoned one (one that ends after a [reset]) included,
  /// after the pool's own clean-up for that worker. An error it throws is
  /// logged and goes no further.
  final void Function(String uuid)? _onWorkerFinished;

  final DownloadQueue _queue;
  final TrackDownloader _downloader;
  final bool Function() _isOffline;
  // Called once per successful download so the manager can bump the
  // downloaded-status version notifier.
  final void Function() _onCompleted;

  int _activeCount = 0;
  int _resetGeneration = 0;
  final Map<String, Future<void> Function()> _activeCancellers = {};
  final Map<String, Future<void>> _activeWorkers = {};
  // Per active job: marks it cancelled by the person. Its
  // generation check then fails for that job alone.
  final Map<String, void Function()> _cancelRequests = {};
  // Per-uuid tombstones so an in-flight worker that's already past its last
  // generation check can still observe the fence at the rename/DB-write
  // boundaries (and clean up). Held for the duration of a [fenceUuid] call,
  // and past it only for an [isOverdue] uuid, until its worker ends: a
  // longer one would block the immediate re-enqueue that callers like
  // enqueueTracksAtQuality rely on.
  final Set<String> _fencedUuids = {};

  /// Whether a delete went on while the download of [uuidId] was still running
  /// and it has not ended yet. Such a uuid stays fenced, and no new download
  /// of it starts, until then.
  bool isOverdue(String uuidId) => _queue.held.contains(uuidId);

  /// Set when a write found no room on the device: [pump] schedules nothing
  /// until [resumeAfterNoSpace] (or a new pool, at the next app start).
  bool get spacePaused => _spacePaused;
  bool _spacePaused = false;

  /// The person resumes downloads: those that found no room are queued again.
  void resumeAfterNoSpace() {
    _spacePaused = false;
    for (final job in _queue.snapshot()) {
      if (job.status case Failed(message: notEnoughSpaceMessage)) {
        _queue.markJobByUuid(job.uuidId, (j) => j.withStatus(const Queued()));
      }
    }
    pump();
  }

  /// Set by a 401: [pump] schedules nothing. Not the offline flag. Cleared
  /// only by [resumeAfterBoundServerBack] (the 401 came from another server
  /// at the address); after a real sign-out the scope rebuild after the next
  /// login drops the pool.
  bool get authPaused => _authPaused;

  bool _authPaused = false;

  /// Set when a request was withheld because the server is not verified:
  /// [pump] schedules nothing until [resumeAfterVerified].
  bool get verifyPaused => _verifyPaused;
  bool _verifyPaused = false;

  /// The next verification arrived: schedules the withheld jobs again. Does
  /// not clear the 401 pause.
  void resumeAfterVerified() {
    _verifyPaused = false;
    pump();
  }

  /// The bound server is verified again after another server's 401: the
  /// 401 pause ends too, and the queued jobs are scheduled.
  void resumeAfterBoundServerBack() {
    _authPaused = false;
    resumeAfterVerified();
  }

  /// True iff [uuidId] is currently being fenced by [fenceUuid]. Workers
  /// poll this at every commit checkpoint to bail out cleanly when their
  /// download is being deleted out from under them.
  bool isFenced(String uuidId) => _fencedUuids.contains(uuidId);

  /// Schedules queued jobs. Idempotent — safe to call repeatedly.
  void pump() {
    // Paused while offline. Jobs sit in `queued` and get picked up by [pump]
    // again on recovery.
    if (_isOffline() || _authPaused || _verifyPaused || _spacePaused) return;
    while (_activeCount < maxConcurrent) {
      final idx = _queue.findFirstQueuedIndex();
      if (idx < 0) return;
      _activeCount++;
      _queue.markJob(idx, _queue.jobAt(idx).withStatus(const Active()));
      // Don't await — let workers run concurrently. Errors are captured into
      // the job's failed state.
      final generation = _resetGeneration;
      final uuidId = _queue.jobAt(idx).uuidId;
      final worker = _runJob(uuidId, generation);
      _activeWorkers[uuidId] = worker;
      unawaited(
        worker.whenComplete(() {
          // Only this worker's own entry: an abandoned worker finishing late
          // must not drop a newer worker's.
          if (identical(_activeWorkers[uuidId], worker)) {
            // Only drops the entry: the removed future is not waited for.
            unawaited(_activeWorkers.remove(uuidId));
          }
          try {
            _onWorkerFinished?.call(uuidId);
          } catch (error, stack) {
            developer.log(
              'onWorkerFinished failed',
              name: 'WorkerPool',
              error: error,
              stackTrace: stack,
            );
          }
        }),
      );
    }
  }

  /// Removes any queued job for [uuidId] and fences an active worker so it
  /// abandons the in-flight download before committing. Awaits the active
  /// worker (if any) so the caller can safely clear DB state afterward
  /// without racing against a late `_commitDownload`.
  ///
  /// The wait ends after [deleteWorkerWaitBound]. A worker still running then
  /// is [isOverdue]: its fence stays until it ends, so it records nothing.
  Future<void> fenceUuid(String uuidId) => fenceUuids([uuidId]);

  /// The person cancelled the download of [uuidId] in progress. The
  /// downloader stops at its next check up to the row swap, so
  /// it records nothing and drops its partial file, and its response stream
  /// is cancelled. The job's outcome decides the row: any outcome but success
  /// removes it (as a cancelled queued row) and the slot goes to the next
  /// job; a commit whose row swap had already happened wins, and
  /// the row is Completed.
  /// Completes when the worker has finished. No-op when [uuidId] is not
  /// downloading.
  Future<void> cancelActive(String uuidId) async {
    final request = _cancelRequests[uuidId];
    final worker = _activeWorkers[uuidId];
    if (request == null || worker == null) return;
    request();
    final canceller = _activeCancellers[uuidId];
    if (canceller != null) {
      try {
        await canceller();
      } catch (_) {}
    }
    try {
      await worker;
    } catch (_) {}
  }

  /// Bulk variant of [fenceUuid].
  Future<void> fenceUuids(Iterable<String> uuids) async {
    final list = uuids.toList(growable: false);
    if (list.isEmpty) return;
    _fencedUuids.addAll(list);
    try {
      for (final uuid in list) {
        _queue.removeJob(uuid);
      }
      final running = <String>{};
      await _cancelAndAwait(list, deleteWorkerWaitBound, running);
      _queue.held.addAll(running);
      // Another delete of the uuid may have lifted the fence during the wait.
      _fencedUuids.addAll(running);
    } finally {
      _fencedUuids.removeAll(list.where((uuid) => !isOverdue(uuid)));
    }
  }

  /// Cancels in-flight downloads, bumps the generation, awaits active workers,
  /// clears in-memory queue state, then asks the downloader to remove the
  /// recorded files (through the owned-file clean-up) and the downloads
  /// directory; throws [DownloadsLeftByReset] when a recorded file was left.
  Future<void> reset() async {
    _resetGeneration++;

    final waitedFor = Map<String, Future<void>>.of(_activeWorkers);
    try {
      await _cancelAndAwait(waitedFor.keys, _resetWorkerWait, {});
    } catch (_) {
      // A worker's error does not stop the reset.
    }
    // Forget any worker that did not finish: its generation is already bumped,
    // so a late commit is refused, and a later fence must not wait on it.
    // Only those waited for: a worker started during the wait stays tracked.
    waitedFor.forEach((uuid, worker) {
      if (identical(_activeWorkers[uuid], worker)) {
        // Only drops the entry: the removed future is not waited for.
        unawaited(_activeWorkers.remove(uuid));
      }
    });

    _activeCount = 0;
    _activeCancellers.clear();
    _queue.clearAll();

    await _downloader.deleteDownloadsForReset();
  }

  /// Synchronous teardown path used by DownloadManager.dispose(). It
  /// invalidates workers before owned notifiers are disposed, then asks active
  /// streams to cancel without waiting for them. Workers that finish later
  /// observe the generation mismatch and skip queue/status updates.
  void abort() {
    _resetGeneration++;
    final cancellers = _activeCancellers.values.toList(growable: false);
    _activeCancellers.clear();
    _fencedUuids.clear();
    _activeCount = 0;
    _queue.clearAll();
    for (final canceller in cancellers) {
      unawaited(canceller().catchError((_) {}));
    }
  }

  /// Cancels the in-flight canceller (if any) for each uuid, then awaits the
  /// matching active workers, for at most [bound] in all. Cancelling ALL
  /// workers before awaiting any is the load-bearing ordering: awaiting one
  /// worker before cancelling the rest would serialise the teardown. Workers
  /// are snapshotted up front because a worker completing mid-call mutates
  /// [_activeWorkers]. [running] is left holding the uuids whose worker has
  /// not finished.
  Future<void> _cancelAndAwait(
    Iterable<String> uuids,
    Duration bound,
    Set<String> running,
  ) async {
    final workers = [
      for (final uuid in uuids)
        if (_activeWorkers[uuid] case final worker?)
          _watched(uuid, worker, running),
    ];
    final cancellers = [for (final uuid in uuids) ?_activeCancellers[uuid]];
    if (workers.isEmpty && cancellers.isEmpty) return;
    Future<void> stop() async {
      await Future.wait([
        for (final cancel in cancellers) cancel().catchError((_) {}),
      ]);
      await Future.wait(workers);
    }

    await waitAtMost(stop(), bound, _timer);
  }

  /// [worker], listed in [running] until it ends. An overdue one's end lifts
  /// its fence and lets a waiting download of the uuid start.
  Future<void> _watched(
    String uuidId,
    Future<void> worker,
    Set<String> running,
  ) {
    running.add(uuidId);
    return worker.whenComplete(() {
      running.remove(uuidId);
      if (_queue.held.remove(uuidId)) {
        _fencedUuids.remove(uuidId);
        pump();
      }
    });
  }

  Future<void> _runJob(String uuidId, int generation) async {
    var cancelRequested = false;
    void requestCancel() => cancelRequested = true;
    try {
      if (generation != _resetGeneration) return;
      final idx = _queue.state.jobs.indexWhere(
        (j) => j.uuidId == uuidId && j.isActive,
      );
      if (idx < 0) return;
      final job = _queue.jobAt(idx);
      _cancelRequests[uuidId] = requestCancel;
      Future<void> Function()? registered;
      // A fenced uuid means a delete is in-flight; the downloader treats
      // this exactly like a reset (skip rename, skip DB write, drop the
      // partial file) so the deletion can't be undone by a late commit.
      final outcome = await _downloader.download(
        job: job,
        generationCheck: () =>
            generation == _resetGeneration && !_fencedUuids.contains(uuidId),
        isCancelled: () => cancelRequested,
        onProgress: (progress) {
          _queue.markJobByUuid(
            job.uuidId,
            (j) => j.withStatus(Active(progress: progress)),
            where: (j) => j.isActive,
          );
        },
        registerCanceller: (canceller) {
          // A worker from before a reset must not register over a newer one.
          if (generation != _resetGeneration) return;
          registered = canceller;
          _activeCancellers[job.uuidId] = canceller;
        },
        unregisterCanceller: () {
          if (registered != null &&
              identical(_activeCancellers[job.uuidId], registered)) {
            _activeCancellers.remove(job.uuidId);
          }
        },
      );
      if (generation != _resetGeneration) return;
      _settle(uuidId, outcome, cancelled: cancelRequested);
    } finally {
      // Only this worker's own entry (a newer worker may hold the uuid).
      if (identical(_cancelRequests[uuidId], requestCancel)) {
        _cancelRequests.remove(uuidId);
      }
      if (generation == _resetGeneration) {
        _activeCount--;
        pump();
      }
    }
  }

  /// The queue's end of a finished download. An overdue one's job left the
  /// queue with the delete, so only the pause it calls for applies.
  void _settle(
    String uuidId,
    DownloadOutcome outcome, {
    required bool cancelled,
  }) {
    _pauseFor(outcome.kind);
    if (isOverdue(uuidId)) return;
    if (cancelled && outcome.kind != DownloadOutcomeKind.success) {
      // Cancelled by the person: the row goes whatever else happened (a
      // network failure must not queue it again). A pause the outcome
      // calls for still applies to the other jobs.
      _queue.removeJob(uuidId);
      return;
    }
    switch (outcome.kind) {
      case DownloadOutcomeKind.success:
        _setActive(uuidId, Completed(sizeBytes: outcome.sizeBytes));
        _onCompleted();
      // Back to a fresh Queued: the download restarts from zero, so there is
      // no progress and no error. A transport failure is retried once we're
      // back online; a 401 or a withheld request waits for the pause to end.
      case DownloadOutcomeKind.networkFailure:
      case DownloadOutcomeKind.authRequired:
      case DownloadOutcomeKind.notVerified:
        _setActive(uuidId, const Queued());
      case DownloadOutcomeKind.otherFailure:
        _setActive(
          uuidId,
          Failed(
            message: outcome.errorMessage ?? 'unknown error',
            serverSentence: outcome.serverSentence,
          ),
        );
      case DownloadOutcomeKind.noSpace:
        _setActive(
          uuidId,
          const Failed(
            message: notEnoughSpaceMessage,
            serverSentence: notEnoughSpaceMessage,
          ),
        );
      case DownloadOutcomeKind.cancelled:
        _queue.removeJob(uuidId);
    }
  }

  /// Stops scheduling where the outcome says every other job would end the
  /// same way, so none can hot-loop: a 401 (a sign-out, or another server at
  /// the address), a server not verified, a full device.
  void _pauseFor(DownloadOutcomeKind kind) {
    if (kind == DownloadOutcomeKind.authRequired) _authPaused = true;
    if (kind == DownloadOutcomeKind.notVerified) _verifyPaused = true;
    if (kind == DownloadOutcomeKind.noSpace) _spacePaused = true;
  }

  void _setActive(String uuidId, DownloadStatus status) => _queue.markJobByUuid(
    uuidId,
    (j) => j.withStatus(status),
    where: (j) => j.isActive,
  );
}
