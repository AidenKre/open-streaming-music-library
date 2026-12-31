import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/api_client_provider.dart';
import 'package:frontend/models/conversion_job.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/conversion/conversion_jobs_provider.dart';
import 'package:frontend/services/conversion/dismissed_conversion_failures.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'stub_track_sync.dart';
import 'test_credentials.dart';
import 'test_offline.dart';

Map<String, dynamic> jobJson({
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
class FakeJobsServer {
  final Map<int, Map<String, dynamic>> jobs = {};
  final List<Uri> getRequests = [];

  /// How many GETs wait for their answer now, and the most that did at once.
  int _openGets = 0;
  int mostOpenGets = 0;

  /// Every GET gets 200 without a body, as from a server in front of the
  /// music server.
  bool answersEmptyOk = false;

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

  Map<String, dynamic> nextPostResponse = jobJson();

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
        put(nextPostResponse);
        return http.Response(jsonEncode(nextPostResponse), 200);
      case 'DELETE':
        final id = int.parse(req.url.pathSegments.last);
        final job = jobs[id];
        final active =
            job != null &&
            (job['status'] == 'queued' || job['status'] == 'running');
        if (active) setStatus(id, 'cancelled');
        return http.Response(jsonEncode({'cancelled': active}), 200);
      case 'GET':
        getRequests.add(req.url);
        _openGets++;
        mostOpenGets = max(mostOpenGets, _openGets);
        try {
          return await _answerGet(req);
        } finally {
          _openGets--;
        }
    }
    return http.Response('unexpected', 500);
  });

  Future<http.Response> _answerGet(http.Request req) async {
    final q = req.url.queryParameters;
    final early = snapshotBeforeHold ? jsonEncode(_page(q)) : null;
    await holdGets?.future;
    if (q['status'] == failedJobStatus) {
      if (!failedLookupArrived.isCompleted) failedLookupArrived.complete();
      await holdFailedLookups?.future;
    }
    if (q.containsKey('uuid_id')) {
      if (!settleLookupArrived.isCompleted) settleLookupArrived.complete();
      await holdSettleLookups?.future;
    }
    if (answersEmptyOk) return http.Response('', 200);
    final failure = _nextFailureOf(q);
    if (failure != null) return http.Response('boom', failure);
    if (dropSettleLookups && q['status'] == null) {
      throw http.ClientException('connection refused', req.url);
    }
    return http.Response(early ?? jsonEncode(_page(q)), 200);
  }

  /// The status code the GET with the query [q] fails with, if it does.
  int? _nextFailureOf(Map<String, String> q) {
    if (q['status'] == failedJobStatus &&
        failNextFailedLookupsWith.isNotEmpty) {
      return failNextFailedLookupsWith.removeAt(0);
    }
    if (failNextGetsWith.isNotEmpty) return failNextGetsWith.removeAt(0);
    final lookupOf = (int.tryParse(q['cursor'] ?? '') ?? -1) + 1;
    final fails =
        q['status'] == null && failSettleLookupsFor.contains(lookupOf);
    return fails ? 500 : null;
  }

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

/// The dismissed failures kept in memory (a restart shares one instance).
class MemoryDismissedFailures implements DismissedConversionFailures {
  final Set<int> ids = {};

  @override
  Future<Set<int>> read() async => {...ids};

  @override
  Future<void> add(int jobId) async => ids.add(jobId);
}

/// A dismissed-failures store whose save always fails.
class UnsavedDismissedFailures extends MemoryDismissedFailures {
  @override
  Future<void> add(int jobId) async => throw StateError('disk full');
}

class JobsHarness {
  JobsHarness(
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
  final FakeJobsServer server;
  final RecordingTrackSync sync;
  final TestOffline offline;
  final ApiClient api;
  final MemoryDismissedFailures dismissed;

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
  ConversionsRead get read => container.read(conversionsReadProvider);

  Future<ConversionJob> enqueue({String uuidId = 'abc'}) => notifier.enqueue(
    uuidId: uuidId,
    targetCodec: 'aac',
    targetBitrateKbps: 192,
    baseRevision: 1,
  );
}

JobsHarness jobsHarness({
  bool offline = false,
  FakeJobsServer? server,
  String baseUrl = 'http://localhost:8000',
  MemoryDismissedFailures? dismissed,
}) {
  final s = server ?? FakeJobsServer();
  final d = dismissed ?? MemoryDismissedFailures();
  final api = testApiClient(baseUrl, s.client);
  final sync = RecordingTrackSync();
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
  return JobsHarness(container, s, sync, off, api, d);
}
