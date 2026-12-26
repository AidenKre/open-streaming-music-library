// What a restart of the app tells of the deletions sent before it.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/library_tools_api.dart';
import 'package:frontend/services/activity/activity_feed.dart';
import 'package:frontend/services/activity/activity_registration.dart';
import 'package:frontend/services/deletion/delete_job.dart';
import 'package:frontend/services/deletion/delete_jobs_wiring.dart';
import 'package:frontend/services/deletion/deletion_activity.dart';
import 'package:frontend/services/duplicates/duplicates_delete_rules.dart';
import 'package:frontend/services/operations/durable_submission.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_record_pruner.dart';

import '../../helpers/delete_jobs_harness.dart';
import '../../helpers/duplicate_fixtures.dart';
import '../../helpers/run_async_until.dart';
import '../../helpers/server_binding.dart';
import '../../helpers/test_container.dart';

/// The app over one database and one server, started again and again.
class _App {
  _App._(this.h);

  static Future<_App> start() async {
    final h = await DeleteJobsHarness.create();
    addTearDown(h.dispose);
    await h.verify();
    return _App._(h).._attach();
  }

  final DeleteJobsHarness h;
  late ProviderContainer _container;

  void _attach() {
    _container = ProviderContainer.test(
      overrides: [
        deleteJobsManagerProvider.overrideWithValue(h.manager),
        activitySourcesProvider.overrideWithValue([deletionActivityProvider]),
      ],
    )..listen(activityFeedProvider, (_, _) {});
  }

  /// Closes the app and starts it again; the calls to the server count anew.
  Future<void> restart() async {
    await h.manager.quiesce();
    h.api.calls.clear();
    h.manager = h.build();
    _attach();
    h.manager.request('coldStart');
    await h.settlePass();
  }

  /// Closes the app and starts it again with the app's own providers, where
  /// no server is reached and no pass is asked for.
  Future<void> restartUnreached() async {
    await h.manager.quiesce();
    h.api.calls.clear();
    final gate = ControlledGate(h.db);
    addTearDown(gate.dispose);
    _container = testContainer(
      db: h.db,
      gate: gate.gate,
      offline: true,
      overrides: [
        libraryToolsApiProvider.overrideWithValue(h.api),
        activitySourcesProvider.overrideWithValue([deletionActivityProvider]),
      ],
    )..listen(activityFeedProvider, (_, _) {});
  }

  /// Removes the old records as on a day [later] than now.
  Future<void> prune({required Duration later}) => UploadRecordPruner(
    intents: UploadIntentStore(db: h.db, binding: h.binding, clock: h.clock),
    submissions: DurableSubmission(
      db: h.db,
      binding: h.binding,
      clock: h.clock,
    ),
    unfinishedDeletionJobs: () async => const {},
    now: () => DateTime.fromMillisecondsSinceEpoch(
      h.clock.nowUtcMs(),
      isUtc: true,
    ).add(later),
  ).runOnce(h.token);

  Future<List<String>> titles() async {
    await _container.pump();
    return [
      for (final item in _container.read(activityFeedProvider))
        if (!item.cleared) item.title,
    ];
  }

  void closeBanner(String op) => _container
      .read(activityFeedCommandsProvider)
      .dismissFromBanner('deletion:$op');

  void serverSays(String op, String status, List<String> itemStatuses) =>
      h.api.serverJobs[op] = deletionJobJson(op, status: status, [
        for (final (i, itemStatus) in itemStatuses.indexed)
          deletionItemJson('$op-$i', status: itemStatus),
      ]);

  Future<void> poll() async {
    h.timers.fire();
    await h.settlePass();
  }

  /// Sends a deletion of [tracks] tracks, which ends in [phase].
  Future<void> delete(int tracks, DeleteJobPhase phase) async {
    final accept = h.api.onCreateJob;
    if (phase == DeleteJobPhase.rejected) {
      h.api.onCreateJob = (_) async =>
          throw apiError(409, 'operation_conflict');
    }
    final op = await h.submitAll([for (var i = 0; i < tracks; i++) ('t$i', 1)]);
    await h.settlePass();
    h.api.onCreateJob = accept;
    switch (phase) {
      case DeleteJobPhase.completed:
        serverSays(op, 'succeeded', List.filled(tracks, 'deleted'));
      case DeleteJobPhase.failed:
        serverSays(op, 'failed', List.filled(tracks, 'busy'));
      case DeleteJobPhase.partial:
        serverSays(op, 'partial', [
          'deleted',
          ...List.filled(tracks - 1, 'busy'),
        ]);
      case DeleteJobPhase.unknown:
        h.api.serverJobs.remove(op);
      default:
    }
    if (phase != DeleteJobPhase.accepted) await poll();
    expect(h.job(op)!.phase, phase);
  }
}

void _toldAgainTests() {
  for (final (phase, title) in [
    (DeleteJobPhase.failed, 'Could not delete 3 tracks'),
    (DeleteJobPhase.rejected, 'Could not delete 3 tracks'),
    (DeleteJobPhase.partial, 'Some of 3 tracks were not deleted'),
  ]) {
    test('a deletion that ended as ${phase.name} is told after every restart '
        'until it is dismissed; closing its banner is not enough', () async {
      final app = await _App.start();
      await app.delete(3, phase);
      app.closeBanner('op-1');

      await app.restart();
      expect(await app.titles(), [title]);
      await app.restart();
      expect(await app.titles(), [title]);

      app.h.manager.dismiss('op-1');
      await app.restart();
      expect(await app.titles(), isEmpty);
      expect(app.h.api.calls, isEmpty);
    });
  }

  test('a failed deletion is told after a restart without a '
      'connection', () async {
    final app = await _App.start();
    await app.delete(2, DeleteJobPhase.failed);
    app.h.offline = true;

    await app.restart();

    expect(await app.titles(), ['Could not delete 2 tracks']);
  });

  test('a failed deletion is told at the start of the app, before a server is '
      'reached', () async {
    final app = await _App.start();
    await app.delete(2, DeleteJobPhase.failed);

    await app.restartUnreached();
    await turnsUntil(
      () => app._container.read(activityFeedProvider).isNotEmpty,
      reason: 'the failed deletion is told',
    );

    expect(await app.titles(), ['Could not delete 2 tracks']);
    expect(app.h.api.calls, isEmpty);
  });

  test('a failed deletion is still told when its record is old, which is '
      'removed only once the deletion is dismissed', () async {
    const later = Duration(days: 31);
    final app = await _App.start();
    await app.delete(3, DeleteJobPhase.failed);
    await app.delete(1, DeleteJobPhase.completed);

    await app.prune(later: later);
    expect(
      [for (final row in await app.h.submissions()) row['operation_uuid']],
      ['op-1'],
    );
    await app.restart();
    expect(await app.titles(), ['Could not delete 3 tracks']);

    app.h.manager.dismiss('op-1');
    await app.restart();
    await app.prune(later: later);
    expect(await app.h.submissions(), isEmpty);
  });
}

void _refusalTests() {
  test('a deletion that the server refused with a sentence of its own says it '
      'before and after a restart', () async {
    const sentence = 'Ask the owner of the music folder to let the server in.';
    final app = await _App.start();
    app.h.api.onCreateJob = (_) async => throw ApiException(
      503,
      '{"detail": {"error": "library_folder_unusable", '
      '"message": "$sentence", "retryable": false}}',
    );
    await app.h.submitAll([('t0', 1)]);
    await app.h.settlePass();
    (DeleteJobPhase, String?, String?) refusal() {
      final job = app.h.job('op-1')!;
      return (job.phase, job.rejectionCode, job.rejectionMessage);
    }

    const refused = (
      DeleteJobPhase.rejected,
      'library_folder_unusable',
      sentence,
    );
    expect(refusal(), refused);
    await app.restart();
    expect(refusal(), refused);
    expect(app.h.api.calls, isEmpty);
  });
}

void _forgottenTests() {
  for (final (name, foundBefore) in [
    ('found so before it', true),
    ('found so after it', false),
  ]) {
    test('a deletion that the server has forgotten, $name, is told once after '
        'a restart and then lets the other copy be deleted', () async {
      const title = 'Result unknown for a deletion of 1 track';
      final pair = dupPair('t0', 'other');
      final app = await _App.start();
      bool isBlocked() => duplicateDeleteBlocked(
        pair,
        jobs: app.h.manager.jobs.value,
        submitted: const [],
        unfinishedKnown: true,
      );
      await app.delete(
        1,
        foundBefore ? DeleteJobPhase.unknown : DeleteJobPhase.accepted,
      );
      app.h.api.serverJobs.clear();
      expect(isBlocked(), isTrue);

      await app.restart();
      expect(await app.titles(), [title]);
      expect(isBlocked(), isFalse);

      await app.restart();
      expect(await app.titles(), isEmpty);
      expect(isBlocked(), isFalse);
      expect(app.h.api.calls, isEmpty);
    });
  }
}

void _othersTests() {
  test('after a restart the server is not asked about a deletion that worked, '
      'and one of another sign-in is not told', () async {
    final app = await _App.start();
    await app.delete(3, DeleteJobPhase.completed);
    await app.delete(2, DeleteJobPhase.failed);
    await app.delete(1, DeleteJobPhase.failed);
    await app.h.db.customStatement(
      "UPDATE durable_submissions SET local_binding_id = 'another' "
      "WHERE operation_uuid = 'op-3'",
    );

    await app.restart();

    expect(await app.titles(), ['Could not delete 2 tracks']);
    expect(app.h.manager.jobs.value.keys, ['op-2']);
    expect(app.h.api.calls, isEmpty);
  });

  test('a deletion still running when the app closed is followed to its end, '
      'and one that then worked is not asked about again', () async {
    final app = await _App.start();
    await app.delete(3, DeleteJobPhase.accepted);
    await app.delete(2, DeleteJobPhase.accepted);
    app.serverSays('op-1', 'running', ['deleted', 'running', 'pending']);

    await app.restart();
    expect(await app.titles(), ['Deleting 3 tracks', 'Deleting 2 tracks']);
    expect(app.h.job('op-1')!.phase, DeleteJobPhase.running);

    app
      ..serverSays('op-1', 'failed', ['busy', 'busy', 'busy'])
      ..serverSays('op-2', 'succeeded', ['deleted', 'deleted']);
    await app.poll();
    expect(await app.titles(), ['Could not delete 3 tracks']);

    await app.restart();
    expect(await app.titles(), ['Could not delete 3 tracks']);
    expect(app.h.api.calls, isEmpty);
  });
}

void main() {
  _toldAgainTests();
  _refusalTests();
  _forgottenTests();
  _othersTests();
}
