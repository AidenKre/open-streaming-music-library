import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/api_client_provider.dart';
import 'package:frontend/models/conversion_job.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/background/backoff_schedule.dart';
import 'package:frontend/services/background/single_flight_runner.dart';
import 'package:frontend/services/conversion/dismissed_conversion_failures.dart';
import 'package:riverpod/riverpod.dart';

final conversionJobsProvider =
    NotifierProvider<ConversionJobsNotifier, List<ConversionJob>>(
      ConversionJobsNotifier.new,
    );

/// How the last read of the server's list went since
/// [ConversionJobsNotifier.refreshAll]: an empty list means "none" only after
/// [loaded]; [unknown] until the first answer.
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

/// The conversions the app knows of. While one is active it asks the server
/// about them every few seconds; offline or signed out it stops, and
/// [refreshAll] or [enqueue] starts it again.
class ConversionJobsNotifier extends Notifier<List<ConversionJob>> {
  ConversionJobsNotifier({
    Timer Function(Duration, void Function()) timer = Timer.new,
  }) {
    _runner = SingleFlightRunner(
      name: 'conversions',
      pass: _pass,
      backoff: BackoffSchedule(),
      timer: timer,
    );
  }

  /// The time between two questions while a conversion is active, and the
  /// least after one that failed.
  static const _pollInterval = Duration(seconds: 3);

  static const _activePageSize = 50;
  static const _maxActivePages = 20;

  /// The server's largest page.
  static const _failedPageSize = 200;
  static const _maxFailedPages = 5;

  late final SingleFlightRunner _runner;

  /// Set by [refreshAll] until a pass begins: the answers of one that began
  /// before it do not count.
  bool _refreshWanted = false;

  /// Whether the failed jobs are still to be read. They are read once for each
  /// refresh, so that one which failed while the app was closed is shown.
  bool _failuresUnread = false;

  /// The failed jobs dismissed in this run (also when saving the dismissal
  /// failed, so the row stays hidden until the app restarts).
  final _dismissed = <int>{};

  @override
  List<ConversionJob> build() {
    ref.onDispose(_runner.quiesce);
    return const [];
  }

  /// Enqueues a conversion and asks about it from now on. Throws the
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
    if (!ref.mounted) return job;
    _publish(_merge(state, [job]));
    _runner.request('enqueue', bypassBackoff: true);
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
    if (!cancelled || !ref.mounted) return;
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
    if (!ref.mounted) return;
    _refreshWanted = true;
    ref.read(conversionsReadProvider.notifier).set(ConversionsRead.unknown);
    _runner.request('refresh', bypassBackoff: true);
    await _runner.whenIdle();
  }

  /// Hides a failed job from the list, also after a restart (the id is
  /// kept in [dismissedConversionFailuresProvider]). Any other job is left
  /// alone. Never throws: a dismissal that could not be saved is only
  /// logged, and the row may come back after a restart.
  Future<void> dismiss(int jobId) async {
    if (!ref.mounted) return;
    final job = _findByJobId(jobId);
    if (job == null || !job.isFailed) return;
    _dismissed.add(jobId);
    _publish([
      for (final j in state)
        if (j.jobId != jobId) j,
    ]);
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
    if (listEquals(next, state)) return;
    state = next;
  }

  /// Asks once. It does nothing offline, where a request would only fail, and
  /// without a session, where a failed one would turn the app offline.
  Future<PassOutcome> _pass(Set<String> _) async {
    if (ref.read(offlineModeProvider) || !ref.read(hasSessionProvider)) {
      return const PassDone();
    }
    if (_refreshWanted) {
      _refreshWanted = false;
      _failuresUnread = true;
    }
    var isComplete = false;
    try {
      isComplete = await _askAndPublish();
    } catch (e, st) {
      debugPrint('Conversion job poll failed: $e\n$st');
      if (ref.mounted) _tellRead(ConversionsRead.failed);
    }
    if (!ref.mounted) return const PassDone();
    if (!isComplete) {
      return const PassFailed(
        BackoffReason.transient,
        retryAfter: _pollInterval,
      );
    }
    final isAnyActive = state.any((job) => job.isActive);
    return PassDone(rerunAfter: isAnyActive ? _pollInterval : null);
  }

  void _tellRead(ConversionsRead read) {
    if (_refreshWanted) return;
    ref.read(conversionsReadProvider.notifier).set(read);
  }

  /// False when something of it could not be read; what was read is still
  /// published.
  Future<bool> _askAndPublish() async {
    final active = await _readPages(
      activeJobStatuses,
      pageSize: _activePageSize,
      maxPages: _maxActivePages,
    );
    if (!ref.mounted) return false;
    final failed = await _readNewFailures();
    if (!ref.mounted) return false;
    final ended = await _lookUpEnded(active);
    if (!ref.mounted) return false;

    // No await from here to the publish: a conversion accepted while the
    // answers were out supersedes a failure among them.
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
    _tellRead(failed == null ? ConversionsRead.failed : ConversionsRead.loaded);
    if (next.any((job) => job.isDone && _isActiveIn(before, job.jobId))) {
      _syncLibrary();
    }
    // One after another: each save reads the stored list and writes it back.
    for (final id in superseded) {
      if (!ref.mounted) break;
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
      if (!ref.mounted || next == null || (cursor != null && next <= cursor)) {
        break;
      }
      cursor = next;
    }
    return jobs;
  }

  /// The failed jobs that were not dismissed, when they are still to be read;
  /// null when they could not be.
  Future<List<ConversionJob>?> _readNewFailures() async {
    if (!_failuresUnread) return const [];
    try {
      final failed = await _readPages(
        failedJobStatus,
        pageSize: _failedPageSize,
        maxPages: _maxFailedPages,
      );
      if (!ref.mounted) return null;
      final dismissed = failed.isEmpty
          ? const <int>{}
          : await ref.read(dismissedConversionFailuresProvider).read();
      _failuresUnread = false;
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
      if (!ref.mounted) break;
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
        if (!ref.mounted || e is NetworkException) break;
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
