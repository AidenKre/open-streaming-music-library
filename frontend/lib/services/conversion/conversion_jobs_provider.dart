import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/api_client_provider.dart';
import 'package:frontend/models/conversion_job.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/conversion/dismissed_conversion_failures.dart';
import 'package:riverpod/riverpod.dart';

final conversionJobsProvider =
    NotifierProvider<ConversionJobsNotifier, List<ConversionJob>>(
      ConversionJobsNotifier.new,
    );

/// What the last poll of the current [ConversionJobsNotifier.refreshAll]
/// generation read from the server: an empty list means "none" only after
/// [loaded]; [unknown] before the first successful read, [failed] after a
/// poll that threw.
enum ConversionsRead { unknown, loaded, failed }

/// The read status beside the job list, kept by [ConversionJobsNotifier].
final conversionsReadProvider =
    NotifierProvider<ConversionsReadNotifier, ConversionsRead>(
      ConversionsReadNotifier.new,
    );

class ConversionsReadNotifier extends Notifier<ConversionsRead> {
  @override
  ConversionsRead build() => ConversionsRead.unknown;

  void set(ConversionsRead value) => state = value;
}

/// The comma-separated active-status filter `GET /jobs` accepts.
const activeJobStatuses = 'queued,running';

/// The status filter of the failure lookup a
/// [ConversionJobsNotifier.refreshAll] makes once: a job that failed while the
/// app was closed is shown.
const failedJobStatus = 'failed';

class ConversionJobsNotifier extends Notifier<List<ConversionJob>> {
  @visibleForTesting
  static Duration pollInterval = const Duration(seconds: 3);

  /// Ceiling for the failure backoff (the interval doubles per consecutive
  /// failed poll and resets on the next success).
  @visibleForTesting
  static Duration maxPollBackoff = const Duration(seconds: 30);

  /// Page size for the active-set fetch. Mutable so tests can exercise the
  /// cursor-following path without minting 50+ jobs.
  @visibleForTesting
  static int activePageSize = 50;

  /// Upper bound on active-set pages per poll (guards a misbehaving cursor).
  static const _maxActivePages = 20;

  /// Page size for the failed-conversion lookup: the server's largest page
  /// (`GET /jobs` allows up to 200). Mutable so tests can exercise the
  /// cursor-following path.
  @visibleForTesting
  static int failedLookupPageSize = 200;

  /// Upper bound on failed-lookup pages (5 x 200 = at most 1,000 jobs).
  static const _maxFailedPages = 5;

  Timer? _pollTimer;
  bool _pollInFlight = false;
  bool _disposed = false;
  int _consecutiveFailures = 0;

  /// Set by [refreshAll] until an active-set fetch that STARTED after it
  /// succeeds. While set, polling keeps rescheduling (with backoff) even with
  /// no locally-known active job -- otherwise a discovery poll that fails on
  /// a cold start/resume (empty local state, e.g. a 503) would never retry
  /// and server-side jobs would stay invisible until the next recovery edge.
  bool _discoveryPending = false;

  /// Bumped per [refreshAll]; a poll only satisfies discovery if it began at
  /// the current generation (one already in flight when [refreshAll] was
  /// called may predate the gap it's meant to cover).
  int _discoveryGeneration = 0;

  /// Set by [refreshAll] until a failure lookup of the current generation
  /// succeeds: the failed jobs are fetched once per [refreshAll], so a job
  /// that failed while the app was closed is shown.
  bool _failureLookupPending = false;

  /// The failed jobs dismissed in this run (also when saving the dismissal
  /// failed, so the row stays hidden until the app restarts).
  final _dismissed = <int>{};

  @override
  List<ConversionJob> build() {
    ref.onDispose(() {
      _disposed = true;
      _pollTimer?.cancel();
      _pollTimer = null;
    });
    return const [];
  }

  /// Enqueues a conversion and starts polling for it. Throws the
  /// `ApiException`/`NetworkException` from the POST unchanged -- the
  /// caller maps it to user-facing text.
  Future<ConversionJob> enqueue({
    required String uuidId,
    required String targetCodec,
    required int? targetBitrateKbps,
    required int? baseRevision,
  }) async {
    final job = await ref
        .read(jobsApiProvider)
        .postConversionJob(
          uuidId: uuidId,
          targetCodec: targetCodec,
          targetBitrateKbps: targetBitrateKbps,
          baseRevision: baseRevision,
        );
    if (_disposed) return job;
    _publish(_merge(state, [job]));
    _consecutiveFailures = 0;
    _scheduleNextPoll();
    // The accepted conversion supersedes this track's earlier failures,
    // whichever button started it.
    final superseded = [
      for (final j in state)
        if (j.isFailed && j.uuidId == job.uuidId && j.jobId < job.jobId)
          j.jobId,
    ];
    for (final id in superseded) {
      await dismiss(id);
    }
    return job;
  }

  /// Cancels a job and reflects the result locally immediately (polling
  /// will also pick it up, but this avoids waiting a full poll interval).
  /// A poll already in flight can't revert this: [_merge] never moves a
  /// terminal local job back to an active status.
  Future<void> cancel(int jobId) async {
    final cancelled = await ref.read(jobsApiProvider).cancelJob(jobId);
    if (!cancelled || _disposed) return;
    final existing = _findByJobId(jobId);
    if (existing != null) {
      _publish(
        _merge(state, [existing.withStatus(const ConversionCancelled())]),
      );
    }
  }

  /// Discovers any queued/running jobs this client doesn't know about yet
  /// (e.g. from a previous app session or another device), settles the
  /// final state of tracked jobs that finished while we weren't polling
  /// (offline, backgrounded), and resumes polling while any is active.
  /// Called from recovery (reconnect/cold start/resume). Never throws.
  Future<void> refreshAll() async {
    if (_disposed) return;
    _discoveryPending = true;
    _failureLookupPending = true;
    _discoveryGeneration++;
    ref.read(conversionsReadProvider.notifier).set(ConversionsRead.unknown);
    _pollTimer?.cancel();
    _pollTimer = null;
    await _poll();
  }

  /// Hides a failed job from the list, also after a restart (the id is
  /// kept in [dismissedConversionFailuresProvider]). Any other job is left
  /// alone. Never throws: a dismissal that could not be saved is only
  /// logged, and the row may come back after a restart.
  Future<void> dismiss(int jobId) async {
    if (_disposed) return;
    final job = _findByJobId(jobId);
    if (job == null || !job.isFailed) return;
    _dismissed.add(jobId);
    _publish([
      for (final j in state)
        if (j.jobId != jobId) j,
    ]);
    if (_disposed) return;
    await _saveDismissal(jobId);
  }

  Future<void> _saveDismissal(int jobId) async {
    try {
      await ref.read(dismissedConversionFailuresProvider).add(jobId);
    } catch (e) {
      debugPrint('Conversion failure dismissal not saved: $e');
    }
  }

  ConversionJob? _findByJobId(int jobId) {
    for (final job in state) {
      if (job.jobId == jobId) return job;
    }
    return null;
  }

  /// Folds [fetched] into [current]: updates known jobs, appends new ones.
  /// A fetched non-terminal status never overwrites a terminal local one --
  /// the backend never reactivates a finished job (retry mints a new one),
  /// so that combination can only be a stale in-flight poll racing a local
  /// cancel.
  List<ConversionJob> _merge(
    List<ConversionJob> current,
    Iterable<ConversionJob> fetched,
  ) {
    final next = [...current];
    for (final job in fetched) {
      final index = next.indexWhere((j) => j.jobId == job.jobId);
      if (index == -1) {
        next.add(job);
      } else if (next[index].isTerminal && job.isActive) {
        continue;
      } else {
        next[index] = job;
      }
    }
    return next;
  }

  /// Assigns [next] only if it differs, so an unchanged poll doesn't rebuild
  /// every watcher (each track row and the Conversions page).
  void _publish(List<ConversionJob> next) {
    if (_disposed) return;
    if (listEquals(next, state)) return;
    state = next;
  }

  void _scheduleNextPoll() {
    if (_disposed) return;
    _pollTimer?.cancel();
    final backoff = pollInterval * math.pow(2, _consecutiveFailures).toInt();
    final delay = backoff > maxPollBackoff ? maxPollBackoff : backoff;
    _pollTimer = Timer(delay, _poll);
  }

  /// One poll. Self-reschedules only while a job is active (or a
  /// [refreshAll] discovery is still pending) -- the next poll is queued
  /// after this one finishes, so polls never overlap. Gated on online: while
  /// offline it neither fetches nor reschedules; the recovery registry's
  /// `networkRecovered` edge calls [refreshAll] to restart it. Also a no-op
  /// with no server configured (first install / after Disconnect): the
  /// request would fail as a NetworkException, which the API client treats
  /// as "server unreachable" and flips the app into offline mode. Failures
  /// are logged and retried with exponential backoff; nothing escapes (this
  /// runs from a bare Timer callback).
  Future<void> _poll() async {
    if (_disposed || _pollInFlight) return;
    if (ref.read(offlineModeProvider)) return;
    if (!ref.read(hasSessionProvider)) return;
    _pollInFlight = true;
    var ok = false;
    final generation = _discoveryGeneration;
    try {
      ok = await _pollOnce(generation);
    } catch (e, st) {
      debugPrint('Conversion job poll failed: $e\n$st');
      if (!_disposed && generation == _discoveryGeneration) {
        ref.read(conversionsReadProvider.notifier).set(ConversionsRead.failed);
      }
    } finally {
      _pollInFlight = false;
    }
    if (_disposed) return;
    _consecutiveFailures = ok ? 0 : math.min(_consecutiveFailures + 1, 16);
    if (_discoveryPending ||
        _failureLookupPending ||
        state.any((j) => j.isActive)) {
      _scheduleNextPoll();
    }
  }

  /// One poll's fetches and merge. False when something of it could not be
  /// read; what was read is still published.
  Future<bool> _pollOnce(int generation) async {
    final active = await _readPages(
      activeJobStatuses,
      pageSize: activePageSize,
      maxPages: _maxActivePages,
    );
    if (_disposed) return true;
    if (generation == _discoveryGeneration) _discoveryPending = false;
    final failed = await _readNewFailures(generation);
    if (_disposed) return true;
    final ended = await _lookUpEnded(active);
    if (_disposed) return true;

    // No await from here to the publish: a conversion accepted while this poll
    // waited supersedes a failure it fetched.
    final superseded = [
      for (final job in failed ?? const <ConversionJob>[])
        if (!_dismissed.contains(job.jobId) && _isSuperseded(job, active))
          job.jobId,
    ];
    _dismissed.addAll(superseded);
    final before = state;
    final next = _merge(
      [
        for (final job in before)
          if (!ended.vanished.contains(job.jobId)) job,
      ],
      [
        ...active,
        ...ended.settled,
        for (final job in failed ?? const <ConversionJob>[])
          if (!_dismissed.contains(job.jobId)) job,
      ],
    );
    _publish(next);
    // After the publish, so the page never says there are none before its rows
    // show.
    if (generation == _discoveryGeneration) {
      ref
          .read(conversionsReadProvider.notifier)
          .set(
            failed == null ? ConversionsRead.failed : ConversionsRead.loaded,
          );
    }
    if (next.any((job) => job.isDone && _isActiveIn(before, job.jobId))) {
      _syncLibrary();
    }
    // One after another: each save reads the stored list and writes it back.
    for (final id in superseded) {
      if (_disposed) break;
      await _saveDismissal(id);
    }
    return ended.isComplete && failed != null;
  }

  static bool _isActiveIn(List<ConversionJob> jobs, int jobId) =>
      jobs.any((job) => job.jobId == jobId && job.isActive);

  /// Whether a later conversion of the track of [failure] is known.
  bool _isSuperseded(ConversionJob failure, List<ConversionJob> active) => state
      .followedBy(active)
      .any((job) => job.uuidId == failure.uuidId && job.jobId > failure.jobId);

  /// Every job with one of [statuses], up to [maxPages] pages: a cursor that
  /// does not move on, or never ends, stops it.
  Future<List<ConversionJob>> _readPages(
    String statuses, {
    required int pageSize,
    required int maxPages,
  }) async {
    final api = ref.read(jobsApiProvider);
    final jobs = <ConversionJob>[];
    int? cursor;
    for (var page = 0; page < maxPages; page++) {
      final result = await api.getJobsPage(
        status: statuses,
        cursor: cursor,
        limit: pageSize,
        retry: false,
      );
      jobs.addAll(result.jobs);
      final next = result.nextCursor;
      if (_disposed || next == null || (cursor != null && next <= cursor)) {
        break;
      }
      cursor = next;
    }
    return jobs;
  }

  /// The failed jobs that were not dismissed, when they are still to be read;
  /// null when they could not be.
  Future<List<ConversionJob>?> _readNewFailures(int generation) async {
    if (!_failureLookupPending || generation != _discoveryGeneration) {
      return const [];
    }
    try {
      final failed = await _readPages(
        failedJobStatus,
        pageSize: failedLookupPageSize,
        maxPages: _maxFailedPages,
      );
      if (_disposed) return null;
      final dismissed = failed.isEmpty
          ? const <int>{}
          : await ref.read(dismissedConversionFailuresProvider).read();
      if (generation == _discoveryGeneration) _failureLookupPending = false;
      return [
        for (final job in failed)
          if (job.isFailed && !dismissed.contains(job.jobId)) job,
      ];
    } catch (e) {
      debugPrint('Conversion failure lookup failed: $e');
      return null;
    }
  }

  /// How each job that is no longer among the [active] ones ended. One whose
  /// lookup failed is in neither list; one the server no longer has is in
  /// `vanished`.
  Future<({List<ConversionJob> settled, Set<int> vanished, bool isComplete})>
  _lookUpEnded(List<ConversionJob> active) async {
    final api = ref.read(jobsApiProvider);
    final settled = <ConversionJob>[];
    final vanished = <int>{};
    var isComplete = true;
    for (final job in state) {
      if (_disposed) break;
      if (!job.isActive || _isActiveIn(active, job.jobId)) continue;
      try {
        // The cursor is exclusive: this is the job itself, if it still exists.
        final found = await api.getJobs(
          uuidId: job.uuidId,
          cursor: job.jobId - 1,
          limit: 1,
          retry: false,
        );
        final match = found.where((j) => j.jobId == job.jobId).firstOrNull;
        match == null ? vanished.add(job.jobId) : settled.add(match);
      } catch (e) {
        debugPrint('Conversion job settle lookup failed: $e');
        isComplete = false;
        // The other lookups would fail the same way.
        if (_disposed || e is NetworkException) break;
        if (ref.read(offlineModeProvider)) break;
      }
    }
    return (settled: settled, vanished: vanished, isComplete: isComplete);
  }

  /// A finished conversion raised the track's revision on the server: stale
  /// downloads and the next edit go by it.
  void _syncLibrary() => unawaited(
    ref.read(trackSyncProvider.notifier).syncFresh().catchError((Object e) {
      debugPrint('Post-conversion sync failed: $e');
      return false;
    }),
  );
}
