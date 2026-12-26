import 'dart:async';
import 'dart:developer' as developer;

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
    Timer Function(Duration, void Function()) timer = Timer.new,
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
  /// or server switch forever). Delete fences are not bounded.
  static const Duration resetWorkerWaitBound = Duration(seconds: 5);
  final Duration _resetWorkerWait;

  /// Arms [reset]'s bound on the wait for cancelled workers. Test seam:
  /// `Timer.new` in the app.
  final Timer Function(Duration, void Function()) _timer;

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

  // One for each running worker. Those a reset gave up on are not counted.
  final Set<Object> _slots = {};
  int _resetGeneration = 0;
  final Map<String, Future<void> Function()> _activeCancellers = {};
  final Map<String, Future<void>> _activeWorkers = {};
  // For each worker whose request has no answer yet: gives that request up.
  final Map<Object, void Function()> _unanswered = {};
  // Per active job: marks it cancelled by the person. Its
  // generation check then fails for that job alone.
  final Map<String, void Function()> _cancelRequests = {};
  // Per-uuid tombstones held only for the duration of a [fenceUuid] call so
  // an in-flight worker that's already past its last generation check can
  // still observe the fence at the rename/DB-write boundaries (and clean up).
  // Scoped this narrowly because a long-lived tombstone would block the
  // immediate re-enqueue that callers like enqueueTracksAtQuality rely on.
  final Set<String> _fencedUuids = {};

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
    if (_isOffline() || _authPaused || _verifyPaused) return;
    while (_slots.length < maxConcurrent) {
      final idx = _queue.findFirstQueuedIndex();
      if (idx < 0) return;
      final slot = Object();
      _slots.add(slot);
      _queue.markJob(idx, _queue.jobAt(idx).withStatus(const Active()));
      // Don't await — let workers run concurrently. Errors are captured into
      // the job's failed state.
      final generation = _resetGeneration;
      final uuidId = _queue.jobAt(idx).uuidId;
      final worker = _runJob(uuidId, generation, slot);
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

  /// Ends every request that still waits for its answer and queues its job
  /// again: the connection it waits on may be lost without a word. A body that
  /// is arriving is left alone.
  void endUnansweredRequests() {
    for (final giveUp in _unanswered.values.toList()) {
      giveUp();
    }
  }

  /// Removes any queued job for [uuidId] and fences an active worker so it
  /// abandons the in-flight download before committing. Awaits the active
  /// worker (if any) so the caller can safely clear DB state afterward
  /// without racing against a late `_commitDownload`.
  ///
  /// The fence is released once this future completes; callers that need the
  /// uuid blocked for longer should hold the fence themselves.
  Future<void> fenceUuid(String uuidId) async {
    _fencedUuids.add(uuidId);
    try {
      _queue.removeJob(uuidId);
      await _cancelAndAwait([uuidId]);
    } finally {
      _fencedUuids.remove(uuidId);
    }
  }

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
      await _cancelAndAwait(list);
    } finally {
      _fencedUuids.removeAll(list);
    }
  }

  /// Cancels in-flight downloads, bumps the generation, awaits active workers,
  /// clears in-memory queue state, then asks the downloader to remove the
  /// recorded files (through the owned-file clean-up) and the downloads
  /// directory; throws [DownloadsLeftByReset] when a recorded file was left.
  Future<void> reset() async {
    _resetGeneration++;

    final waitedForSlots = _slots.toList(growable: false);
    final waitedFor = Map<String, Future<void>>.of(_activeWorkers);
    await _cancelAndAwait(
      waitedFor.keys.toList(growable: false),
      bound: _resetWorkerWait,
    );
    // Forget any worker that did not finish: its generation is already bumped,
    // so a late commit is refused, and a later fence must not wait on it.
    // Only those waited for: a worker started during the wait stays tracked.
    waitedFor.forEach((uuid, worker) {
      if (identical(_activeWorkers[uuid], worker)) {
        // Only drops the entry: the removed future is not waited for.
        unawaited(_activeWorkers.remove(uuid));
        _activeCancellers.remove(uuid);
      }
    });
    _slots.removeAll(waitedForSlots);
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
    _slots.clear();
    _queue.clearAll();
    for (final canceller in cancellers) {
      unawaited(canceller().catchError((_) {}));
    }
  }

  /// Cancels the in-flight canceller (if any) for each uuid, then awaits the
  /// matching active workers in parallel. Cancelling ALL workers before
  /// awaiting any is the load-bearing ordering: awaiting one worker before
  /// cancelling the rest would serialise the teardown. Workers are snapshotted
  /// up front because a worker completing mid-call mutates [_activeWorkers].
  ///
  /// With a [bound] (reset only) the wait for the workers gives up after that
  /// long; without one (the delete fences) it waits for as long as it takes.
  Future<void> _cancelAndAwait(
    Iterable<String> uuids, {
    Duration? bound,
  }) async {
    final list = uuids.toList(growable: false);
    if (list.isEmpty) return;
    final workers = [
      for (final uuid in list)
        if (_activeWorkers[uuid] != null) _activeWorkers[uuid]!,
    ];
    for (final uuid in list) {
      final canceller = _activeCancellers[uuid];
      if (canceller != null) {
        try {
          await canceller();
        } catch (_) {}
      }
    }
    if (workers.isEmpty) return;
    if (bound == null) {
      await Future.wait(workers);
      return;
    }
    // Bounded: stop waiting after [bound]; the timer is cancelled as soon as
    // the workers finish first so none outlives the call.
    final done = Completer<void>();
    final timer = _timer(bound, () {
      if (!done.isCompleted) done.complete();
    });
    unawaited(
      Future.wait(workers).then<void>(
        (_) {
          if (!done.isCompleted) done.complete();
        },
        onError: (Object _) {
          if (!done.isCompleted) done.complete();
        },
      ),
    );
    await done.future;
    timer.cancel();
  }

  /// Takes the progress of one download of [uuidId] and shows it when it comes
  /// to another whole percent: each change of the queue copies its list and
  /// tells all who watch it, and a download reports every chunk.
  void Function(double progress) _progressOf(String uuidId) {
    var shownPercent = 0;
    return (progress) {
      final percent = (progress * 100).floor();
      if (percent == shownPercent) return;
      shownPercent = percent;
      _queue.markJobByUuid(
        uuidId,
        (j) => j.withStatus(Active(progress: progress)),
        where: (j) => j.isActive,
      );
    };
  }

  /// Puts the running job of [uuidId] back, without progress or error.
  void _requeue(String uuidId) => _queue.markJobByUuid(
    uuidId,
    (j) => j.withStatus(const Queued()),
    where: (j) => j.isActive,
  );

  /// Puts the [outcome] of a download that nobody cancelled or reset on its
  /// job. [isGivenUp]: the pool ended its request ([endUnansweredRequests]).
  void _record(
    String uuidId,
    DownloadOutcome outcome, {
    required bool isGivenUp,
  }) {
    switch (outcome.kind) {
      case DownloadOutcomeKind.success:
        _queue.markJobByUuid(
          uuidId,
          (j) => j.withStatus(Completed(sizeBytes: outcome.sizeBytes)),
          where: (j) => j.isActive,
        );
        _onCompleted();
      case DownloadOutcomeKind.networkFailure:
        // Transport failure: queued again, so the worker pool retries once
        // we're back online. The download restarts from zero.
        _requeue(uuidId);
      case DownloadOutcomeKind.authRequired:
        // A 401 (a sign-out, or another server at the address): back to
        // queued, and stop scheduling so the job can't hot-loop on 401s.
        _requeue(uuidId);
        _authPaused = true;
      case DownloadOutcomeKind.otherFailure:
        _queue.markJobByUuid(
          uuidId,
          (j) => j.withStatus(_failedBy(outcome)),
          where: (j) => j.isActive,
        );
      case DownloadOutcomeKind.cancelled:
        if (isGivenUp) {
          _requeue(uuidId);
        } else {
          _queue.removeJob(uuidId);
        }
      case DownloadOutcomeKind.notVerified:
        // Nothing was sent: stop scheduling until the next verification,
        // so the job can't hot-loop.
        _requeue(uuidId);
        _verifyPaused = true;
    }
  }

  Future<void> _runJob(String uuidId, int generation, Object slot) async {
    var cancelRequested = false;
    void requestCancel() => cancelRequested = true;
    var isAnswered = false;
    var isGivenUp = false;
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
        onProgress: _progressOf(uuidId),
        registerCanceller: (canceller) {
          // A worker from before a reset must not register over a newer one.
          if (generation != _resetGeneration) return;
          registered = canceller;
          _activeCancellers[job.uuidId] = canceller;
          if (isAnswered) return;
          _unanswered[slot] = () {
            isGivenUp = true;
            unawaited(canceller());
          };
        },
        unregisterCanceller: () {
          // The first is the request's: what follows reads the answer.
          isAnswered = true;
          _unanswered.remove(slot);
          if (registered != null &&
              identical(_activeCancellers[job.uuidId], registered)) {
            _activeCancellers.remove(job.uuidId);
          }
        },
      );
      if (generation != _resetGeneration) return;
      if (cancelRequested && outcome.kind != DownloadOutcomeKind.success) {
        // Cancelled by the person: the row goes whatever else happened (a
        // network failure must not queue it again). A pause the outcome
        // calls for still applies to the other jobs.
        _queue.removeJob(uuidId);
        if (outcome.kind == DownloadOutcomeKind.authRequired) {
          _authPaused = true;
        }
        if (outcome.kind == DownloadOutcomeKind.notVerified) {
          _verifyPaused = true;
        }
        return;
      }
      _record(uuidId, outcome, isGivenUp: isGivenUp);
    } finally {
      // Only this worker's own entry (a newer worker may hold the uuid).
      if (identical(_cancelRequests[uuidId], requestCancel)) {
        _cancelRequests.remove(uuidId);
      }
      _slots.remove(slot);
      if (generation == _resetGeneration) pump();
    }
  }
}

Failed _failedBy(DownloadOutcome outcome) => Failed(
  message: outcome.errorMessage ?? 'unknown error',
  serverSentence: outcome.serverSentence,
  isFinal: outcome.isFinal,
);
