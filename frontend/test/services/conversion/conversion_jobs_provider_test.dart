import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/api_client_provider.dart';
import 'package:frontend/models/conversion_job.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/conversion/conversion_jobs_provider.dart';
import 'package:frontend/services/conversion/dismissed_conversion_failures.dart';
import 'package:frontend/services/recovery/recoverable.dart';
import 'package:frontend/services/recovery/recovery_service.dart';
import '../../helpers/test_credentials.dart';
import '../../helpers/test_offline.dart';

Map<String, dynamic> _jobJson({
  int jobId = 1,
  String uuidId = 'abc',
  String status = 'queued',
  String? errorText,
}) => {
  'job_id': jobId,
  'uuid_id': uuidId,
  'target_codec': 'aac',
  'target_container': 'm4a',
  'target_bitrate': 192,
  'status': status,
  'error_text': errorText,
  'created_at': 1000,
  'updated_at': 1000,
};

/// In-memory `/jobs` backend implementing the real contract: comma-separated
/// `status`, `uuid_id`, exclusive ascending `cursor`, `limit`, and a non-null
/// `nextCursor` when the page was full.
class _FakeJobsServer {
  final Map<int, Map<String, dynamic>> jobs = {};
  final List<Uri> getRequests = [];
  int postCount = 0;
  int deleteCount = 0;

  /// When set, the next GETs answer with this status code instead.
  final List<int> failNextGetsWith = [];

  /// When set, the next GETs with `status=failed` answer with this status
  /// code instead (no other GET is affected).
  final List<int> failNextFailedLookupsWith = [];

  /// Job ids whose per-job settle lookup answers 500 (the active-set GET
  /// is unaffected).
  final Set<int> failSettleLookupsFor = {};

  /// When true, every per-job settle lookup fails in transport (the server
  /// stopped answering), as a dropped connection does.
  bool dropSettleLookups = false;

  /// When set, GETs wait on this before answering (simulates in-flight).
  Completer<void>? holdGets;

  /// When set, only the failed-status lookup waits on this before answering;
  /// [failedLookupArrived] completes when such a lookup has arrived.
  Completer<void>? holdFailedLookups;
  final Completer<void> failedLookupArrived = Completer<void>();

  /// When set, only the per-job settle lookups (GETs that carry `uuid_id`)
  /// wait on this before answering; [settleLookupArrived] completes when
  /// such a lookup has arrived.
  Completer<void>? holdSettleLookups;
  final Completer<void> settleLookupArrived = Completer<void>();

  /// When true, a held GET's response is computed when the request ARRIVES
  /// (before the hold) -- models a response already on the wire while local
  /// state changes underneath it.
  bool snapshotBeforeHold = false;

  Map<String, dynamic> nextPostResponse = _jobJson();

  void put(Map<String, dynamic> job) => jobs[job['job_id'] as int] = job;

  void setStatus(int jobId, String status) =>
      jobs[jobId] = {...jobs[jobId]!, 'status': status};

  /// GETs that fetched the whole active set (vs a per-job settle lookup).
  int get activeSetGets => getRequests
      .where((u) => u.queryParameters['status'] == activeJobStatuses)
      .length;

  MockClient get client => MockClient((req) async {
    switch (req.method) {
      case 'POST':
        postCount++;
        put(nextPostResponse);
        return http.Response(jsonEncode(nextPostResponse), 200);
      case 'DELETE':
        deleteCount++;
        final id = int.parse(req.url.pathSegments.last);
        final job = jobs[id];
        final active =
            job != null &&
            (job['status'] == 'queued' || job['status'] == 'running');
        if (active) setStatus(id, 'cancelled');
        return http.Response(jsonEncode({'cancelled': active}), 200);
      case 'GET':
        getRequests.add(req.url);
        final hold = holdGets;
        final early = snapshotBeforeHold
            ? jsonEncode(_page(req.url.queryParameters))
            : null;
        if (hold != null) await hold.future;
        if (req.url.queryParameters['status'] == failedJobStatus) {
          if (!failedLookupArrived.isCompleted) failedLookupArrived.complete();
          final failedHold = holdFailedLookups;
          if (failedHold != null) await failedHold.future;
        }
        if (req.url.queryParameters.containsKey('uuid_id')) {
          if (!settleLookupArrived.isCompleted) settleLookupArrived.complete();
          final settleHold = holdSettleLookups;
          if (settleHold != null) await settleHold.future;
        }
        if (req.url.queryParameters['status'] == 'failed' &&
            failNextFailedLookupsWith.isNotEmpty) {
          return http.Response('boom', failNextFailedLookupsWith.removeAt(0));
        }
        if (failNextGetsWith.isNotEmpty) {
          return http.Response('boom', failNextGetsWith.removeAt(0));
        }
        final q = req.url.queryParameters;
        if (dropSettleLookups && q['status'] == null) {
          throw http.ClientException('connection refused', req.url);
        }
        final lookupOf = (int.tryParse(q['cursor'] ?? '') ?? -1) + 1;
        if (q['status'] == null && failSettleLookupsFor.contains(lookupOf)) {
          return http.Response('boom', 500);
        }
        return http.Response(
          early ?? jsonEncode(_page(req.url.queryParameters)),
          200,
        );
    }
    return http.Response('unexpected', 500);
  });

  Map<String, dynamic> _page(Map<String, String> q) {
    final statuses = q['status']?.split(',').toSet();
    final uuid = q['uuid_id'];
    final cursor = int.tryParse(q['cursor'] ?? '') ?? 0;
    final limit = int.parse(q['limit'] ?? '50');
    final ids = jobs.keys.toList()..sort();
    final matching = [
      for (final id in ids)
        if (id > cursor &&
            (uuid == null || jobs[id]!['uuid_id'] == uuid) &&
            (statuses == null || statuses.contains(jobs[id]!['status'])))
          jobs[id]!,
    ];
    final page = matching.take(limit).toList();
    return {
      'data': page,
      'nextCursor': page.length == limit ? page.last['job_id'] : null,
    };
  }
}

class _CountingSync extends TrackSyncNotifier {
  int syncFreshCalls = 0;

  @override
  Future<TrackSyncState> build() async => const TrackSyncState();

  @override
  Future<void> sync() async {}

  @override
  Future<bool> syncFresh() async {
    syncFreshCalls++;
    return true;
  }
}

/// The dismissed failures kept in memory (a restart shares one instance).
class _MemoryDismissed implements DismissedConversionFailures {
  final Set<int> ids = {};

  @override
  Future<Set<int>> read() async => {...ids};

  @override
  Future<void> add(int jobId) async => ids.add(jobId);
}

/// A dismissed-failures store whose save always fails.
class _ThrowingDismissed extends _MemoryDismissed {
  @override
  Future<void> add(int jobId) async => throw StateError('disk full');
}

class _Harness {
  _Harness(
    this.container,
    this.server,
    this.sync,
    this.offline,
    this.api,
    this.dismissed,
  ) {
    _originalDebugPrint = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) => printed.add('$message');
  }
  final ProviderContainer container;
  final _FakeJobsServer server;
  final _CountingSync sync;
  final TestOffline offline;
  final ApiClient api;
  final _MemoryDismissed dismissed;

  /// debugPrint output captured while the harness is open (the notifier
  /// logs caught poll failures through it).
  final List<String> printed = [];
  late final DebugPrintCallback _originalDebugPrint;
  bool _disposed = false;

  void disposeContainer() {
    if (_disposed) return;
    _disposed = true;
    container.dispose();
  }

  /// Disposes the container and restores debugPrint -- must run inside the
  /// test body (the binding verifies debugPrint is restored before
  /// tearDown).
  void close() {
    disposeContainer();
    debugPrint = _originalDebugPrint;
  }

  ConversionJobsNotifier get notifier =>
      container.read(conversionJobsProvider.notifier);
  List<ConversionJob> get jobs => container.read(conversionJobsProvider);

  Future<ConversionJob> enqueue() => notifier.enqueue(
    uuidId: 'abc',
    targetCodec: 'aac',
    targetBitrateKbps: 192,
    baseRevision: 1,
  );
}

_Harness _harness({
  bool offline = false,
  _FakeJobsServer? server,
  String baseUrl = 'http://localhost:8000',
  _MemoryDismissed? dismissed,
}) {
  final s = server ?? _FakeJobsServer();
  final d = dismissed ?? _MemoryDismissed();
  final api = testApiClient(baseUrl, s.client);
  final sync = _CountingSync();
  final off = TestOffline(offline);
  final container = ProviderContainer(
    overrides: [
      apiClientProvider.overrideWithValue(api),
      if (baseUrl.isNotEmpty) ...signedInOverrides,
      trackSyncProvider.overrideWith(() => sync),
      offlineModeProvider.overrideWith(() => off),
      dismissedConversionFailuresProvider.overrideWithValue(d),
    ],
  );
  // Materialise the stubs so `sync`/`off` are the live instances.
  container.read(offlineModeProvider);
  container.read(trackSyncProvider);
  return _Harness(container, s, sync, off, api, d);
}

const _interval = Duration(seconds: 1);

/// Tracks the timers created by code running inside [run] (the notifier's
/// poll timers are created in the zone of the call that scheduled them, and
/// each poll's continuation re-schedules from that same zone).
class _TimerTracker {
  final List<Timer> _timers = [];

  int get pending => _timers.where((t) => t.isActive).length;

  Future<T> run<T>(Future<T> Function() body) => runZoned(
    body,
    zoneSpecification: ZoneSpecification(
      createTimer: (self, parent, zone, duration, callback) {
        final timer = parent.createTimer(zone, duration, callback);
        _timers.add(timer);
        return timer;
      },
    ),
  );
}

void main() {
  setUp(() {
    final originalPoll = ConversionJobsNotifier.pollInterval;
    final originalBackoff = ConversionJobsNotifier.maxPollBackoff;
    final originalPageSize = ConversionJobsNotifier.activePageSize;
    final originalFailedPageSize = ConversionJobsNotifier.failedLookupPageSize;
    addTearDown(() {
      ConversionJobsNotifier.failedLookupPageSize = originalFailedPageSize;
      ConversionJobsNotifier.pollInterval = originalPoll;
      ConversionJobsNotifier.maxPollBackoff = originalBackoff;
      ConversionJobsNotifier.activePageSize = originalPageSize;
    });
    ConversionJobsNotifier.pollInterval = _interval;
    ConversionJobsNotifier.maxPollBackoff = const Duration(seconds: 30);
    ConversionJobsNotifier.activePageSize = 50;
  });

  // testWidgets for its FakeAsync zone: `tester.pump(d)` advances the poll
  // timers deterministically. Each test disposes its container before
  // returning so no timer outlives it (the framework fails on a pending
  // timer, which also proves dispose cancels polling).

  testWidgets('starts with an empty job list', (tester) async {
    final h = _harness();
    expect(h.jobs, isEmpty);
    h.close();
  });

  testWidgets('enqueue adds the new job to state', (tester) async {
    final h = _harness();
    final job = await h.enqueue();

    expect(job.jobId, 1);
    expect(h.jobs, [job]);
    h.close();
  });

  testWidgets(
    'polls on the interval, follows the transition, stops when terminal',
    (tester) async {
      final h = _harness();
      await h.enqueue();
      expect(h.server.getRequests, isEmpty);

      await tester.pump(_interval);
      expect(h.server.activeSetGets, 1);
      expect(h.jobs.single.isQueued, isTrue);

      h.server.setStatus(1, 'running');
      await tester.pump(_interval);
      expect(h.jobs.single.isRunning, isTrue);

      h.server.setStatus(1, 'done');
      await tester.pump(_interval);
      expect(h.jobs.single.isDone, isTrue);

      final gets = h.server.getRequests.length;
      await tester.pump(_interval * 10);
      expect(
        h.server.getRequests.length,
        gets,
        reason: 'no further polling once nothing is active',
      );
      h.close();
    },
  );

  testWidgets('a failed poll keeps polling with backoff, then recovers', (
    tester,
  ) async {
    final h = _harness();
    h.server.failNextGetsWith.addAll([500, 500]);
    await h.enqueue();
    h.server.setStatus(1, 'done');

    await tester.pump(_interval); // t=1s: fails (backoff -> 2s)
    expect(h.server.getRequests, hasLength(1));
    expect(h.jobs.single.isQueued, isTrue);
    expect(h.printed.join(), contains('poll failed'));

    await tester.pump(const Duration(milliseconds: 1900)); // t=2.9s
    expect(h.server.getRequests, hasLength(1), reason: 'backed off to 2s');
    await tester.pump(const Duration(milliseconds: 100)); // t=3s: fails (-> 4s)
    expect(h.server.getRequests, hasLength(2));

    await tester.pump(const Duration(milliseconds: 3900)); // t=6.9s
    expect(h.server.getRequests, hasLength(2), reason: 'backed off to 4s');
    await tester.pump(const Duration(milliseconds: 100)); // t=7s: succeeds
    expect(h.jobs.single.isDone, isTrue);
    h.close();
  });

  testWidgets('backoff resets after a success', (tester) async {
    final h = _harness();
    h.server.failNextGetsWith.add(500);
    await h.enqueue();

    await tester.pump(_interval); // fail -> next in 2s
    await tester.pump(_interval * 2); // success -> next in 1s
    final afterRecovery = h.server.activeSetGets;
    await tester.pump(_interval);
    expect(h.server.activeSetGets, afterRecovery + 1);
    h.close();
  });

  testWidgets('the poll GET is single-attempt (no retry on a 503)', (
    tester,
  ) async {
    final h = _harness();
    h.server.failNextGetsWith.addAll([503, 503, 503]);
    await h.enqueue();

    await tester.pump(_interval);
    // The standard policy would retry a 503 immediately (test delay is 0).
    expect(h.server.getRequests, hasLength(1));
    h.close();
  });

  testWidgets('does not poll while offline; refreshAll resumes once online', (
    tester,
  ) async {
    final h = _harness(offline: true);
    await h.enqueue();

    await tester.pump(_interval * 10);
    await h.notifier.refreshAll();
    await tester.pump(_interval * 10);
    expect(h.server.getRequests, isEmpty);

    h.offline.set(false);
    h.server.setStatus(1, 'running');
    await h.notifier.refreshAll();
    expect(h.server.activeSetGets, 1);
    expect(h.jobs.single.isRunning, isTrue);
    await tester.pump(_interval);
    expect(h.server.activeSetGets, 2, reason: 'polling resumed');
    h.close();
  });

  testWidgets('going offline while a poll is in flight stops the poll loop', (
    tester,
  ) async {
    final h = _harness();
    final timers = _TimerTracker();
    await timers.run(h.enqueue);
    h.server.holdGets = Completer<void>();
    await tester.pump(_interval); // poll fires and is now in flight
    expect(h.server.activeSetGets, 1);

    // Flip offline WHILE the request is outstanding, then let it land.
    h.offline.set(true);
    h.server.setStatus(1, 'running');
    h.server.holdGets!.complete();
    h.server.holdGets = null;
    await tester.pump();
    expect(
      h.jobs.single.isRunning,
      isTrue,
      reason: 'the in-flight response is still applied',
    );

    await tester.pump(_interval * 10);
    expect(
      h.server.getRequests,
      hasLength(1),
      reason: 'no poll was sent after going offline',
    );
    expect(timers.pending, 0, reason: 'the loop stopped, not just idled');
    h.close();
  });

  testWidgets('no poll, timer or state change after dispose', (tester) async {
    final h = _harness();
    await h.enqueue();
    h.server.holdGets = Completer<void>();
    await tester.pump(_interval); // poll fires and is now in flight
    expect(h.server.getRequests, hasLength(1));

    h.disposeContainer();
    h.server.setStatus(1, 'done');
    h.server.holdGets!.complete();
    await tester.pump(_interval * 10);

    expect(h.server.getRequests, hasLength(1));
    expect(h.sync.syncFreshCalls, 0);
    expect(h.printed, isEmpty, reason: 'no use-after-dispose error was caught');
    h.close();
  });

  testWidgets('a Done transition fires one fresh track sync', (tester) async {
    final server = _FakeJobsServer()
      ..put(_jobJson(jobId: 1, uuidId: 'a', status: 'running'))
      ..put(_jobJson(jobId: 2, uuidId: 'b', status: 'running'))
      ..put(_jobJson(jobId: 3, uuidId: 'c', status: 'running'));
    final h = _harness(server: server);
    await h.notifier.refreshAll();
    expect(h.jobs.where((j) => j.isRunning), hasLength(3));
    expect(h.sync.syncFreshCalls, 0);

    // Two finish in the same poll window, one fails.
    server
      ..setStatus(1, 'done')
      ..setStatus(2, 'done')
      ..setStatus(3, 'failed');
    await tester.pump(_interval);
    expect(h.jobs.where((j) => j.isDone), hasLength(2));
    expect(h.sync.syncFreshCalls, 1);

    await tester.pump(_interval * 5);
    expect(h.sync.syncFreshCalls, 1);
    h.close();
  });

  // One job's failed settle lookup must not drop every other job's
  // update; that job stays as it was and settles on a later poll.
  testWidgets('a failed settle lookup skips only that job', (tester) async {
    final server = _FakeJobsServer()
      ..put(_jobJson(jobId: 1, uuidId: 'a', status: 'running'))
      ..put(_jobJson(jobId: 2, uuidId: 'b', status: 'running'));
    final h = _harness(server: server);
    await h.notifier.refreshAll();
    expect(h.jobs.where((j) => j.isRunning), hasLength(2));

    server
      ..failSettleLookupsFor.add(1)
      ..setStatus(1, 'done')
      ..setStatus(2, 'done')
      ..put(_jobJson(jobId: 3, uuidId: 'c', status: 'queued'));
    await tester.pump(_interval);
    ConversionJob job(int id) => h.jobs.firstWhere((j) => j.jobId == id);
    expect(job(1).isRunning, isTrue, reason: 'its lookup failed: unchanged');
    expect(job(2).isDone, isTrue, reason: "job 1's failure does not drop it");
    expect(
      h.jobs.map((j) => j.jobId),
      contains(3),
      reason: 'the new active job is published',
    );
    expect(job(3).isQueued, isTrue);
    expect(h.sync.syncFreshCalls, 1, reason: 'job 2 finished');

    server.failSettleLookupsFor.clear();
    await tester.pump(_interval);
    expect(
      job(1).isRunning,
      isTrue,
      reason: 'a poll with a failed lookup backs off (2 s, not 1 s)',
    );
    await tester.pump(_interval);
    expect(job(1).isDone, isTrue, reason: 'settled once its lookup answers');
    h.close();
  });

  // A transport failure (the server stopped answering) ends the settle
  // loop: no further lookup goes out to an unreachable server, and what
  // was fetched is still published.
  testWidgets('a transport failure on a settle lookup stops the others', (
    tester,
  ) async {
    final server = _FakeJobsServer()
      ..put(_jobJson(jobId: 1, uuidId: 'a', status: 'running'))
      ..put(_jobJson(jobId: 2, uuidId: 'b', status: 'running'))
      ..put(_jobJson(jobId: 3, uuidId: 'c', status: 'running'));
    final h = _harness(server: server);
    await h.notifier.refreshAll();
    expect(h.jobs.where((j) => j.isRunning), hasLength(3));

    server
      ..dropSettleLookups = true
      ..setStatus(1, 'done')
      ..setStatus(2, 'done')
      ..setStatus(3, 'done')
      ..put(_jobJson(jobId: 4, uuidId: 'd', status: 'queued'));
    final before = server.getRequests.length;
    await tester.pump(_interval);
    final lookups = server.getRequests
        .skip(before)
        .where((u) => u.queryParameters['status'] == null);
    expect(lookups, hasLength(1), reason: 'the loop stops at the first');
    expect(
      h.jobs.map((j) => j.jobId),
      contains(4),
      reason: 'the active set is still published',
    );
    h.close();
  });

  testWidgets('a failed or cancelled transition does not sync', (tester) async {
    final h = _harness();
    await h.enqueue();
    h.server.jobs[1] = _jobJson(status: 'failed', errorText: 'nope');
    await tester.pump(_interval);
    expect(h.jobs.single.status, const ConversionFailed(message: 'nope'));
    expect(h.sync.syncFreshCalls, 0);
    h.close();
  });

  testWidgets('finds the active job of a track with >50 historical jobs', (
    tester,
  ) async {
    final server = _FakeJobsServer();
    for (var id = 1; id <= 60; id++) {
      server.put(_jobJson(jobId: id, status: 'done'));
    }
    server.put(_jobJson(jobId: 61, status: 'running'));
    final h = _harness(server: server);

    await h.notifier.refreshAll();
    expect(h.jobs.map((j) => j.jobId), [61]);
    expect(h.jobs.single.isRunning, isTrue);

    // When it finishes it leaves the active set; its final state is still
    // found exactly despite the long history.
    server.setStatus(61, 'done');
    await tester.pump(_interval);
    expect(h.jobs.single.isDone, isTrue);
    final settle = h.server.getRequests.last.queryParameters;
    expect(settle['uuid_id'], 'abc');
    expect(settle['cursor'], '60');
    expect(settle['limit'], '1');
    h.close();
  });

  testWidgets('follows nextCursor across a full active-set page', (
    tester,
  ) async {
    ConversionJobsNotifier.activePageSize = 2;
    final server = _FakeJobsServer();
    for (var id = 1; id <= 5; id++) {
      server.put(_jobJson(jobId: id, uuidId: 'u$id', status: 'queued'));
    }
    final h = _harness(server: server);

    await h.notifier.refreshAll();
    expect(h.jobs.map((j) => j.jobId), [1, 2, 3, 4, 5]);
    expect(server.activeSetGets, 3);
    h.close();
  });

  testWidgets('refreshAll makes one active-set call and settles a job that '
      'finished while offline', (tester) async {
    final h = _harness();
    await h.enqueue(); // job 1, tracked as queued
    h.server.put(_jobJson(jobId: 2, uuidId: 'other', status: 'running'));
    h.server.setStatus(1, 'done');

    await h.notifier.refreshAll();
    expect(h.server.activeSetGets, 1);
    expect(
      h.server.getRequests.first.queryParameters['status'],
      'queued,running',
    );
    expect(h.jobs.firstWhere((j) => j.jobId == 1).isDone, isTrue);
    expect(h.jobs.firstWhere((j) => j.jobId == 2).isRunning, isTrue);
    h.close();
  });

  testWidgets('refreshAll never throws on a server error', (tester) async {
    final h = _harness();
    h.server.failNextGetsWith.add(500);
    await h.notifier.refreshAll();
    expect(h.server.activeSetGets, 1, reason: 'the poll really ran and failed');
    expect(h.printed.join(), contains('poll failed'));
    expect(h.jobs, isEmpty);
    h.close();
  });

  testWidgets(
    'a failed discovery poll (no locally known job) retries with backoff '
    'until it succeeds',
    (tester) async {
      final server = _FakeJobsServer()
        ..put(_jobJson(jobId: 7, uuidId: 'x', status: 'running'));
      final h = _harness(server: server);
      server.failNextGetsWith.addAll([503, 503]);

      await h.notifier.refreshAll(); // t=0: fails (-> retry in 2s)
      expect(server.activeSetGets, 1);
      expect(h.jobs, isEmpty);

      await tester.pump(const Duration(milliseconds: 1900));
      expect(server.activeSetGets, 1, reason: 'backed off to 2s');
      await tester.pump(
        const Duration(milliseconds: 100),
      ); // t=2s: fails (-> 4s)
      expect(server.activeSetGets, 2);
      await tester.pump(const Duration(seconds: 4)); // t=6s: succeeds
      expect(server.activeSetGets, 3);
      expect(h.jobs.single.jobId, 7);
      expect(h.jobs.single.isRunning, isTrue);

      // Discovered an active job -> normal polling continues from here.
      await tester.pump(_interval);
      expect(server.activeSetGets, 4);
      h.close();
    },
  );

  testWidgets('a discovery retry that finds nothing stops polling', (
    tester,
  ) async {
    final h = _harness();
    h.server.failNextGetsWith.add(500);
    await h.notifier.refreshAll(); // fails
    await tester.pump(_interval * 2); // retry succeeds: nothing active
    expect(h.server.activeSetGets, 2);

    await tester.pump(_interval * 30);
    expect(h.server.activeSetGets, 2, reason: 'discovery satisfied');
    h.close();
  });

  testWidgets(
    'cold start with no server configured makes no request and does not '
    'trip offline mode',
    (tester) async {
      final h = _harness(baseUrl: ''); // first install / Disconnect
      var networkFailures = 0;
      void onFailure() => networkFailures++;
      h.api.addNetworkFailureListener(onFailure);
      addTearDown(() => h.api.removeNetworkFailureListener(onFailure));
      final timers = _TimerTracker();

      await timers.run(h.notifier.refreshAll);
      await tester.pump(_interval * 30);

      expect(h.server.getRequests, isEmpty);
      expect(networkFailures, 0);
      expect(h.container.read(offlineModeProvider), isFalse);
      expect(h.printed, isEmpty, reason: 'no failed poll was even attempted');
      expect(timers.pending, 0);
      h.close();
    },
  );

  testWidgets('a tracked job that vanished server-side is dropped', (
    tester,
  ) async {
    final h = _harness();
    await h.enqueue();
    h.server.jobs.remove(1); // pruned server-side

    await tester.pump(_interval);
    final settle = h.server.getRequests.last.queryParameters;
    expect(settle['uuid_id'], 'abc', reason: 'the settle lookup ran');
    expect(settle['cursor'], '0');
    expect(h.jobs, isEmpty, reason: 'dropped, not polled forever');

    final gets = h.server.getRequests.length;
    await tester.pump(_interval * 10);
    expect(h.server.getRequests.length, gets);
    h.close();
  });

  testWidgets(
    'an enqueue landing during an in-flight poll is kept and polled once '
    'per interval',
    (tester) async {
      final server = _FakeJobsServer()
        ..put(_jobJson(jobId: 1, uuidId: 'a', status: 'running'));
      final h = _harness(server: server);
      final timers = _TimerTracker();
      await timers.run(h.notifier.refreshAll);
      expect(h.jobs.single.jobId, 1);

      // The next poll's active-set response is computed now -- before job 2
      // exists -- and held on the wire.
      server
        ..snapshotBeforeHold = true
        ..holdGets = Completer<void>();
      await tester.pump(_interval);
      expect(server.activeSetGets, 2);

      server.nextPostResponse = _jobJson(jobId: 2, uuidId: 'abc');
      await timers.run(h.enqueue); // POST isn't held
      expect(h.jobs.map((j) => j.jobId), [1, 2]);

      server.holdGets!.complete();
      server
        ..holdGets = null
        ..snapshotBeforeHold = false;
      await tester.pump();

      expect(
        h.jobs.map((j) => j.jobId),
        [1, 2],
        reason: 'the stale active set (without job 2) must not drop it',
      );
      expect(h.jobs.firstWhere((j) => j.jobId == 2).isQueued, isTrue);
      expect(timers.pending, 1, reason: 'one poll loop, not two');

      final before = server.activeSetGets;
      await tester.pump(_interval);
      expect(server.activeSetGets, before + 1);
      await tester.pump(_interval);
      expect(server.activeSetGets, before + 2);
      h.close();
    },
  );

  testWidgets(
    'refreshAll + enqueue + recovery firing together leave exactly one '
    'pending poll timer',
    (tester) async {
      final server = _FakeJobsServer()
        ..put(_jobJson(jobId: 1, uuidId: 'a', status: 'running'));
      final h = _harness(server: server);
      final timers = _TimerTracker();
      await timers.run(h.notifier.refreshAll);
      expect(timers.pending, 1);

      final conversionRecovery = h.container
          .read(recoverablesProvider)
          .where(
            (r) => r.recoveryPriority == RecoveryPriority.resumeConversions,
          )
          .single;
      server.nextPostResponse = _jobJson(jobId: 2, uuidId: 'abc');
      await timers.run(
        () => Future.wait([
          h.notifier.refreshAll(),
          h.enqueue(),
          conversionRecovery.recover(RecoveryTrigger.networkRecovered),
        ]),
      );
      await tester.pump();

      expect(h.jobs.map((j) => j.jobId), [1, 2]);
      expect(timers.pending, 1);

      final before = server.activeSetGets;
      await tester.pump(_interval);
      expect(server.activeSetGets, before + 1, reason: 'one poll per interval');
      expect(timers.pending, 1);
      h.close();
    },
  );

  testWidgets('a cancel racing an in-flight poll stays Cancelled', (
    tester,
  ) async {
    final h = _harness();
    final job = await h.enqueue();
    h.server.setStatus(1, 'running');
    h.server.holdGets = Completer<void>();
    await tester.pump(_interval); // poll in flight

    await h.notifier.cancel(job.jobId);
    expect(h.jobs.single.isCancelled, isTrue);

    // The in-flight response was computed while the job was still running.
    h.server.setStatus(1, 'running');
    h.server.holdGets!.complete();
    h.server.holdGets = null;
    await tester.pump();
    expect(h.jobs.single.isCancelled, isTrue);

    final gets = h.server.getRequests.length;
    await tester.pump(_interval * 5);
    expect(h.server.getRequests.length, gets, reason: 'nothing active');
    h.close();
  });

  testWidgets('a poll returning identical data does not notify listeners', (
    tester,
  ) async {
    final h = _harness();
    h.server.nextPostResponse = _jobJson(status: 'running');
    await h.enqueue();
    var notifications = 0;
    h.container.listen(conversionJobsProvider, (_, _) => notifications++);

    await tester.pump(_interval * 3);
    expect(h.server.activeSetGets, 3);
    expect(notifications, 0);

    h.server.setStatus(1, 'done');
    await tester.pump(_interval);
    expect(notifications, 1);
    h.close();
  });

  testWidgets(
    'cancel marks the job cancelled locally when the backend confirms',
    (tester) async {
      final h = _harness();
      final job = await h.enqueue();
      await h.notifier.cancel(job.jobId);

      expect(h.jobs.single.isCancelled, isTrue);
      h.close();
    },
  );

  testWidgets(
    'cancel leaves the job untouched when the backend reports cancelled: false',
    (tester) async {
      final h = _harness();
      final job = await h.enqueue();
      h.server.setStatus(1, 'done'); // already terminal server-side
      await h.notifier.cancel(job.jobId);

      expect(h.jobs.single.isQueued, isTrue);
      h.close();
    },
  );

  testWidgets('refreshAll shows a conversion that failed while the app was '
      'closed', (tester) async {
    final server = _FakeJobsServer()
      ..put(
        _jobJson(
          jobId: 5,
          status: 'failed',
          errorText: 'The conversion failed. The original was kept.',
        ),
      );
    final h = _harness(server: server);
    expect(h.jobs, isEmpty);

    await h.notifier.refreshAll();
    expect(h.jobs.map((j) => j.jobId), [5]);
    expect(
      h.jobs.single.status,
      const ConversionFailed(
        message: 'The conversion failed. The original was kept.',
      ),
    );
    h.close();
  });

  testWidgets('a dismissed failure is not shown again after a restart', (
    tester,
  ) async {
    final server = _FakeJobsServer()
      ..put(_jobJson(jobId: 5, status: 'failed', errorText: 'nope'));
    final dismissed = _MemoryDismissed();
    final first = _harness(server: server, dismissed: dismissed);
    await first.notifier.refreshAll();
    expect(first.jobs.map((j) => j.jobId), [5]);

    await first.notifier.dismiss(5);
    expect(first.jobs, isEmpty);
    first.close();

    final restarted = _harness(server: server, dismissed: dismissed);
    await restarted.notifier.refreshAll();
    expect(restarted.jobs.map((j) => j.jobId), isNot(contains(5)));
    restarted.close();
  });

  testWidgets(
    'the failure lookup runs once per refreshAll, not on every poll',
    (tester) async {
      final server = _FakeJobsServer()
        ..put(_jobJson(jobId: 1, uuidId: 'a', status: 'running'))
        ..put(_jobJson(jobId: 2, uuidId: 'b', status: 'failed'));
      final h = _harness(server: server);
      await h.notifier.refreshAll();
      await tester.pump(_interval * 3);

      final failedLookups = server.getRequests.where(
        (u) => u.queryParameters['status'] == failedJobStatus,
      );
      expect(failedLookups, hasLength(1));
      expect(server.activeSetGets, 4, reason: 'polling went on meanwhile');
      h.close();
    },
  );

  testWidgets('a failure lookup that fails is tried again with the backoff, '
      'and the active set is still published', (tester) async {
    final server = _FakeJobsServer()
      ..put(_jobJson(jobId: 1, uuidId: 'a', status: 'running'))
      ..put(_jobJson(jobId: 2, uuidId: 'b', status: 'failed'))
      ..failNextFailedLookupsWith.add(500);
    final h = _harness(server: server);

    await h.notifier.refreshAll();
    expect(h.jobs.map((j) => j.jobId), [1]);
    expect(h.jobs.single.isRunning, isTrue);
    expect(h.printed.join(), contains('Conversion failure lookup failed'));

    await tester.pump(const Duration(seconds: 2));
    expect(h.jobs.map((j) => j.jobId), [1, 2]);
    expect(h.jobs.last.isFailed, isTrue);
    h.close();
  });

  testWidgets('dismiss leaves an active job alone', (tester) async {
    final server = _FakeJobsServer()
      ..put(_jobJson(jobId: 1, uuidId: 'a', status: 'running'));
    final h = _harness(server: server);
    await h.notifier.refreshAll();

    await h.notifier.dismiss(1);
    expect(h.jobs.map((j) => j.jobId), [1]);
    expect(h.jobs.single.isRunning, isTrue);
    expect(h.dismissed.ids, isEmpty);
    h.close();
  });

  // With no active job to keep the poll going, only the pending failure
  // lookup schedules the next poll.
  testWidgets('a failure lookup that fails with no active job is tried again '
      'with the backoff', (tester) async {
    final server = _FakeJobsServer()
      ..put(_jobJson(jobId: 2, uuidId: 'b', status: 'failed'))
      ..failNextFailedLookupsWith.add(503);
    final h = _harness(server: server);

    await h.notifier.refreshAll();
    expect(h.jobs, isEmpty);
    expect(h.printed.join(), contains('Conversion failure lookup failed'));

    await tester.pump(const Duration(seconds: 2));
    expect(h.jobs.map((j) => j.jobId), [2]);
    h.close();
  });

  testWidgets('the failure lookup follows the cursor', (tester) async {
    ConversionJobsNotifier.failedLookupPageSize = 1;
    final server = _FakeJobsServer()
      ..put(_jobJson(jobId: 2, uuidId: 'b', status: 'failed'))
      ..put(_jobJson(jobId: 3, uuidId: 'c', status: 'failed'));
    final h = _harness(server: server);

    await h.notifier.refreshAll();
    expect(h.jobs.map((j) => j.jobId), [2, 3]);
    h.close();
  });

  testWidgets('the failure lookup asks for the server\'s largest page, once', (
    tester,
  ) async {
    final server = _FakeJobsServer();
    for (var id = 1; id <= 150; id++) {
      server.put(_jobJson(jobId: id, uuidId: 'u$id', status: 'failed'));
    }
    final h = _harness(server: server);

    await h.notifier.refreshAll();

    final failedLookups = server.getRequests
        .where((u) => u.queryParameters['status'] == failedJobStatus)
        .toList();
    expect(failedLookups, hasLength(1));
    expect(failedLookups.single.queryParameters['limit'], '200');
    expect(h.jobs, hasLength(150));
    h.close();
  });

  testWidgets('an accepted new conversion of a track dismisses its older '
      'failed rows, whichever button started it', (tester) async {
    final server = _FakeJobsServer()
      ..put(_jobJson(jobId: 5, uuidId: 'abc', status: 'failed'))
      ..put(_jobJson(jobId: 6, uuidId: 'other', status: 'failed'));
    final h = _harness(server: server);
    await h.notifier.refreshAll();
    expect(h.jobs.map((j) => j.jobId), [5, 6]);

    server.nextPostResponse = _jobJson(jobId: 9, uuidId: 'abc');
    await h.enqueue();

    expect(h.jobs.map((j) => j.jobId), [6, 9]);
    expect(h.dismissed.ids, {5});
    h.close();
  });

  testWidgets('a failure of a track whose later job is active is not shown', (
    tester,
  ) async {
    final server = _FakeJobsServer()
      ..put(_jobJson(jobId: 5, uuidId: 'abc', status: 'failed'))
      ..put(_jobJson(jobId: 6, uuidId: 'other', status: 'failed'))
      ..put(_jobJson(jobId: 9, uuidId: 'abc', status: 'running'));
    final h = _harness(server: server);
    await h.notifier.refreshAll();

    expect(h.jobs.map((j) => j.jobId), [9, 6]);
    expect(h.dismissed.ids, contains(5));
    h.close();
  });

  testWidgets('a failure superseded while its poll waits stays dismissed, '
      'also after a restart', (tester) async {
    final server = _FakeJobsServer();
    final h = _harness(server: server);
    server.nextPostResponse = _jobJson(jobId: 3, uuidId: 'y');
    await h.notifier.enqueue(
      uuidId: 'y',
      targetCodec: 'aac',
      targetBitrateKbps: 192,
      baseRevision: 1,
    );
    server
      ..setStatus(3, 'done')
      ..put(_jobJson(jobId: 5, uuidId: 'abc', status: 'failed'))
      ..holdSettleLookups = Completer<void>();

    final refresh = h.notifier.refreshAll();
    await server.settleLookupArrived.future;
    server.nextPostResponse = _jobJson(jobId: 9, uuidId: 'abc');
    await h.enqueue();
    server.holdSettleLookups!.complete();
    await refresh;

    expect(h.jobs.map((j) => j.jobId), contains(9));
    expect(h.jobs.map((j) => j.jobId), isNot(contains(5)));
    expect(h.dismissed.ids, contains(5));
    h.close();
  });

  testWidgets('a dismissal that cannot be saved still hides the row', (
    tester,
  ) async {
    final server = _FakeJobsServer()
      ..put(_jobJson(jobId: 5, status: 'failed', errorText: 'nope'));
    final h = _harness(server: server, dismissed: _ThrowingDismissed());
    await h.notifier.refreshAll();
    expect(h.jobs.map((j) => j.jobId), [5]);

    await h.notifier.dismiss(5);
    expect(h.jobs, isEmpty);
    expect(
      h.printed.join(),
      contains('Conversion failure dismissal not saved'),
    );
    h.close();
  });

  testWidgets('a read whose failure lookup fails is a failed read, not an '
      'empty one', (tester) async {
    final h = _harness();
    h.server.failNextFailedLookupsWith.add(503);

    await h.notifier.refreshAll();

    expect(h.container.read(conversionsReadProvider), ConversionsRead.failed);
    h.close();
  });

  testWidgets('the read is not loaded while its failure lookup is in flight', (
    tester,
  ) async {
    final h = _harness();
    h.server.holdFailedLookups = Completer<void>();

    final refresh = h.notifier.refreshAll();
    await h.server.failedLookupArrived.future;
    expect(h.container.read(conversionsReadProvider), ConversionsRead.unknown);

    h.server.holdFailedLookups!.complete();
    await refresh;
    expect(h.container.read(conversionsReadProvider), ConversionsRead.loaded);
    h.close();
  });
}
