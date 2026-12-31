// What the deletion manager loads as unfinished: this device's deletions that
// the server has not answered, and of the server's job list only the unfinished
// ones, as thousands may be finished.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_exception.dart';
import 'package:frontend/models/dto/library_tools_dtos.dart';
import 'package:frontend/services/deletion/delete_job.dart';
import 'package:frontend/services/operations/durable_submission.dart';

import '../../helpers/delete_jobs_harness.dart';

/// A server whose job list answers what the filter asks for.
class _FilteringApi extends FakeLibraryToolsApi {
  _FilteringApi({super.gate});

  final listRequests = <({String? after, bool unfinished})>[];
  bool _unfinished = false;

  @override
  Future<DeletionJobPageDto> listJobs({
    String? after,
    int? limit,
    bool unfinished = false,
    Future<void>? abortTrigger,
    bool waitForBinding = true,
  }) {
    listRequests.add((after: after, unfinished: unfinished));
    _unfinished = unfinished;
    return super.listJobs(
      after: after,
      limit: limit,
      unfinished: unfinished,
      abortTrigger: abortTrigger,
      waitForBinding: waitForBinding,
    );
  }
}

/// Stored submissions whose first list of unanswered rows arrives when the test
/// says so.
class _SlowFirstRead extends DurableSubmission {
  _SlowFirstRead({
    required super.db,
    required super.binding,
    required super.clock,
  });

  final wasRead = Completer<void>();
  final arrives = Completer<void>();

  @override
  Future<List<SubmissionRecord>> unresolved({
    required String bindingToken,
    String? kind,
  }) async {
    final isFirst = !wasRead.isCompleted;
    final rows = await super.unresolved(bindingToken: bindingToken, kind: kind);
    if (isFirst) {
      wasRead.complete();
      await arrives.future;
    }
    return rows;
  }
}

DeletionJobSummaryDto _summary(String op, String status, int created) =>
    DeletionJobSummaryDto.fromJson({
      'operation_uuid': op,
      'created_at': created,
      'status': status,
      'item_count': 1,
      'state_counts': {status == 'accepted' ? 'pending' : 'deleted': 1},
    });

void main() {
  late DeleteJobsHarness h;
  late _FilteringApi api;

  setUp(() async {
    h = await DeleteJobsHarness.create();
    await h.manager.quiesce();
    api = _FilteringApi(gate: h.gate.gate);
    h.api = api;
    h.manager = h.build();
    await h.verify();
  });

  tearDown(() => h.dispose());

  test('only unfinished jobs are listed and read, whatever the number of '
      'finished ones', () async {
    final all = [
      for (var i = 0; i < 201; i++) _summary('done-$i', 'succeeded', 5000 - i),
      _summary('live-1', 'accepted', 10),
      _summary('live-2', 'accepted', 5),
    ];
    for (final op in ['live-1', 'live-2']) {
      h.api.serverJobs[op] = deletionJobJson(op, [
        deletionItemJson('u-$op'),
      ], status: 'pending');
    }
    // The server pages the whole list, or only its unfinished jobs.
    h.api.onListJobs = (after, limit) async {
      final rows = [
        for (final j in all)
          if (!api._unfinished || j.status == 'accepted') j,
      ];
      final start = after == null ? 0 : int.parse(after);
      final end = (start + limit!).clamp(0, rows.length);
      return DeletionJobPageDto(
        jobs: rows.sublist(start, end),
        nextAfter: end < rows.length ? '$end' : null,
      );
    };

    expect(await h.manager.loadUnfinished(), isTrue);

    expect(api.listRequests, isNotEmpty);
    expect(api.listRequests.every((r) => r.unfinished), isTrue);
    expect(api.listRequests, hasLength(1));
    expect(
      h.api.callsOf('getJob'),
      unorderedEquals(['getJob live-1', 'getJob live-2']),
    );
    expect(h.manager.jobs.value.keys, containsAll(['live-1', 'live-2']));
  });

  test('it follows the cursor over several pages of unfinished jobs', () async {
    final all = [
      for (var i = 0; i < 230; i++) _summary('live-$i', 'accepted', 1000 - i),
    ];
    for (final j in all) {
      h.api.serverJobs[j.operationUuid] = deletionJobJson(j.operationUuid, [
        deletionItemJson('u-${j.operationUuid}'),
      ], status: 'pending');
    }
    h.api.onListJobs = (after, limit) async {
      final start = after == null ? 0 : int.parse(after);
      final end = (start + limit!).clamp(0, all.length);
      return DeletionJobPageDto(
        jobs: all.sublist(start, end),
        nextAfter: end < all.length ? '$end' : null,
      );
    };

    expect(await h.manager.loadUnfinished(), isTrue);

    expect(api.listRequests.map((r) => r.after), [null, '100', '200']);
    expect(api.listRequests.every((r) => r.unfinished), isTrue);
    expect(h.api.callsOf('getJob'), hasLength(230));
  });

  test('a cursor the server repeats ends the read with false', () async {
    h.api.onListJobs = (after, limit) async => DeletionJobPageDto(
      jobs: [_summary('live-1', 'accepted', 10)],
      nextAfter: 'same',
    );

    expect(await h.manager.loadUnfinished(), isFalse);
    expect(api.listRequests.map((r) => r.after), [null, 'same']);
  });

  _unansweredTests(() => h);
}

/// [harness] gives the one of the test that runs.
void _unansweredTests(DeleteJobsHarness Function() harness) {
  test(
    'it holds the deletions of this device that the server has not answered, '
    'before a pass asks about them',
    () async {
      final h = harness();
      h.api.onCreateJob = (_) async =>
          throw NetworkException('timeout', attemptsMade: 1);
      await h.submitAll([('t1', 3)]);
      await h.settlePass();
      await h.manager.quiesce();
      h.manager = h.build();

      expect(await h.manager.loadUnfinished(), isTrue);

      final job = h.job('op-1')!;
      expect(job.phase, DeleteJobPhase.unconfirmed);
      expect(job.targets.single.uuidId, 't1');
      expect(h.api.callsOf('createJob'), hasLength(1));
    },
  );

  test('a deletion that had left this device when the app was closed is one '
      'whose answer is unknown', () async {
    final h = harness();
    final answer = Completer<DeletionJobDto>();
    h.api.onCreateJob = (_) => answer.future;
    await h.submitAll([('t1', 3)]);
    await h.pump();
    final closed = h.manager;
    h.manager = h.build();

    expect(await h.manager.loadUnfinished(), isTrue);

    expect(h.job('op-1')!.phase, DeleteJobPhase.unconfirmed);
    answer.completeError(NetworkException('timeout', attemptsMade: 1));
    await closed.quiesce();
  });

  test('a deletion of this device that is answered meanwhile keeps its '
      'answer', () async {
    final h = harness();
    h.api.onCreateJob = (_) async =>
        throw NetworkException('timeout', attemptsMade: 1);
    await h.submitAll([('t1', 3)]);
    await h.settlePass();
    await h.manager.quiesce();
    final submissions = _SlowFirstRead(
      db: h.db,
      binding: h.binding,
      clock: h.clock,
    );
    h.manager = h.build(submissions: submissions);

    final loaded = h.manager.loadUnfinished();
    await Future.any([loaded, submissions.wasRead.future]);
    expect(submissions.wasRead.isCompleted, isTrue);
    h.api.serverJobs['op-1'] = deletionJobJson('op-1', [
      deletionItemJson('t1', status: 'deleted'),
    ], status: 'succeeded');
    h.manager.request('test');
    await h.settlePass();
    expect(h.job('op-1')!.phase, DeleteJobPhase.completed);
    submissions.arrives.complete();

    expect(await loaded, isTrue);
    expect(h.job('op-1')!.phase, DeleteJobPhase.completed);
  });
}
