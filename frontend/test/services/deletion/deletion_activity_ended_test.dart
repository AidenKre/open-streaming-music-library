import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/activity/activity_item.dart';
import 'package:frontend/models/dto/library_tools_dtos.dart';
import 'package:frontend/services/activity/activity_feed.dart';
import 'package:frontend/services/activity/activity_registration.dart';
import 'package:frontend/services/deletion/delete_job.dart';
import 'package:frontend/services/deletion/delete_jobs_wiring.dart';
import 'package:frontend/services/deletion/deletion_activity.dart';

import '../../helpers/delete_jobs_harness.dart';

/// The activity feed over the deletions of a real manager.
class _Deletions {
  _Deletions._(this.h);

  static Future<_Deletions> start() async {
    final h = await DeleteJobsHarness.create();
    addTearDown(h.dispose);
    await h.verify();
    return _Deletions._(h).._container.listen(activityFeedProvider, (_, _) {});
  }

  final DeleteJobsHarness h;
  late final _container = ProviderContainer.test(
    overrides: [
      deleteJobsManagerProvider.overrideWithValue(h.manager),
      activitySourcesProvider.overrideWithValue([deletionActivityProvider]),
    ],
  );

  Future<List<ActivityItem>> items() async {
    await _container.pump();
    return _container.read(activityFeedProvider);
  }

  Future<Map<String, String>> titles() async => {
    for (final item in await items()) item.id: item.title,
  };

  void serverSays(String op, String status, List<String> itemStatuses) =>
      h.api.serverJobs[op] = deletionJobJson(op, status: status, [
        for (final (i, itemStatus) in itemStatuses.indexed)
          deletionItemJson('$op-$i', status: itemStatus),
      ]);

  /// Opens [op] from the history.
  Future<void> open(String op) async {
    h.manager.follow(op);
    await h.settlePass();
  }

  /// The next read of the jobs under way.
  Future<void> poll() async {
    h.timers.fire();
    await h.settlePass();
  }

  /// Submits a deletion of two tracks, `op-1`, and brings it to [phase].
  Future<void> submitted(DeleteJobPhase phase) async {
    if (phase == DeleteJobPhase.rejected) {
      h.api.onCreateJob = (_) async =>
          throw apiError(409, 'operation_conflict');
    }
    await h.submitAll([('a', 1), ('b', 2)]);
    await h.settlePass();
    switch (phase) {
      case DeleteJobPhase.failed:
        serverSays('op-1', 'failed', ['failed', 'busy']);
      case DeleteJobPhase.partial:
        serverSays('op-1', 'partial', ['deleted', 'busy']);
      case DeleteJobPhase.unknown:
        h.api.serverJobs.remove('op-1');
      default:
    }
    if (phase != DeleteJobPhase.accepted) await poll();
    expect(h.job('op-1')!.phase, phase);
  }
}

void _historyTests() {
  test('a deletion that had ended before it was opened from the history is no '
      'news; one this session sent, saw running or was told is under way '
      'is', () async {
    final deletions = await _Deletions.start();
    final h = deletions.h;
    await deletions.submitted(DeleteJobPhase.failed);
    deletions
      ..serverSays('old-failed', 'failed', ['failed'])
      ..serverSays('old-partial', 'partial', ['deleted', 'busy'])
      ..serverSays('seen', 'running', ['running', 'pending', 'pending'])
      ..serverSays('listed', 'failed', ['failed']);
    h.api.onListJobs = (_, _) async => const DeletionJobPageDto(
      jobs: [
        DeletionJobSummaryDto(
          operationUuid: 'listed',
          createdAt: 1,
          status: 'running',
          itemCount: 1,
          stateCounts: {'running': 1},
        ),
      ],
      nextAfter: null,
    );

    await h.manager.loadUnfinished();
    for (final op in ['old-failed', 'old-partial', 'seen', 'op-1']) {
      await deletions.open(op);
    }
    await deletions.open('old-failed');
    deletions.serverSays('seen', 'partial', ['deleted', 'busy', 'busy']);
    await deletions.poll();

    expect(await deletions.titles(), {
      'deletion:op-1': 'Could not delete 2 tracks',
      'deletion:listed': 'Could not delete 1 track',
      'deletion:seen': 'Some of 3 tracks were not deleted',
    });
    expect(h.job('old-failed')!.phase, DeleteJobPhase.failed);
    expect(h.job('old-partial')!.phase, DeleteJobPhase.partial);
  });
}

void _dismissTests() {
  test('a deletion that failed, ended in part or has no known end leaves when '
      'it is dismissed, and the next read does not bring it back', () async {
    for (final phase in [
      DeleteJobPhase.failed,
      DeleteJobPhase.rejected,
      DeleteJobPhase.partial,
      DeleteJobPhase.unknown,
    ]) {
      final deletions = await _Deletions.start();
      await deletions.submitted(phase);
      expect(await deletions.items(), hasLength(1), reason: phase.name);

      deletions.h.manager.dismiss('op-1');
      expect(await deletions.items(), isEmpty, reason: phase.name);

      await deletions.open('op-1');
      deletions.h.manager.dismiss('op-1');
      expect(await deletions.items(), isEmpty, reason: phase.name);
      expect(deletions.h.job('op-1')!.phase, phase);
    }
  });

  test('a read that was under way when the deletion was dismissed does not '
      'bring it back', () async {
    final deletions = await _Deletions.start();
    await deletions.submitted(DeleteJobPhase.failed);
    final h = deletions.h;
    final asked = Completer<void>();
    final answer = Completer<DeletionJobDto>();
    h.api.onGetJob = (_) {
      asked.complete();
      return answer.future;
    };
    h.manager.follow('op-1');
    await asked.future;

    h.manager.dismiss('op-1');
    answer.complete(DeletionJobDto.fromJson(h.api.serverJobs['op-1']));
    await h.settlePass();

    expect(await deletions.items(), isEmpty);
  });

  test('a deletion under way cannot be dismissed: it says how it '
      'ends', () async {
    final deletions = await _Deletions.start();
    await deletions.submitted(DeleteJobPhase.accepted);
    deletions.h.manager
      ..dismiss('op-1')
      ..dismiss('no such deletion');
    expect(await deletions.titles(), {'deletion:op-1': 'Deleting 2 tracks'});

    deletions.serverSays('op-1', 'failed', ['failed', 'failed']);
    await deletions.poll();
    expect(await deletions.titles(), {
      'deletion:op-1': 'Could not delete 2 tracks',
    });
  });
}

void main() {
  _historyTests();
  _dismissTests();
}
