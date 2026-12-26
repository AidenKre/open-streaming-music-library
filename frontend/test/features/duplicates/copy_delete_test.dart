// Deleting one copy of the pair on screen, never both.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_exception.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/dto/library_tools_dtos.dart';
import 'package:frontend/models/track_selection.dart';
import 'package:frontend/services/deletion/delete_job.dart';

import '../../helpers/delete_jobs_harness.dart';
import '../../helpers/run_async_until.dart';
import 'duplicates_harness.dart';

void main() {
  _requestTests();
  _offerTests();
  _handedOverTests();
  _freedTests();
}

/// Presses Delete on both copies of the pair m, which opens nothing.
void _expectOff(DuplicatesHarness h) {
  expect(h.copies.canDelete, isFalse);
  h.copyCommands
    ..pressDelete('m1')
    ..pressDelete('m2');
  expect(h.destinations, isEmpty);
}

void _requestTests() {
  test('the review is asked for the pressed copy at the revision that was read '
      'last, with its facts, and the other copy must remain', () async {
    DuplicatePairDto pair({required int revisionOf2}) => dupPair(
      'm1',
      'm2',
      trackA: dupTrack('m1', revision: 3),
      trackB: dupTrack(
        'm2',
        revision: revisionOf2,
        codec: 'mp3',
        bitrateKbps: 319.6,
        sampleRateHz: null,
        album: 'Hive',
        // 02:00 UTC on 15 March 2026, still the 14th in the zone.
        addedAt: 1773540000,
      ),
    );
    final h = await DuplicatesHarness.opened(
      server: FakeDuplicatesServer([pair(revisionOf2: 7)]),
    );
    await h.offers((state) => state.canDelete);

    // Nothing that is drawn tells the two revisions apart.
    h.server.pairs = [pair(revisionOf2: 8)];
    h
      ..coverWith(const OpenStats())
      ..goBack();
    await turnsUntil(
      () => h.lists.length == 2,
      reason: 'the list is read again',
    );
    await pumpEventQueue();
    h.copyCommands
      ..pressDelete('f1')
      ..pressDelete('m2')
      ..pressDelete('m1');
    final requests = [
      for (final destination in h.destinations)
        (destination as OpenDeletionReview).request,
    ];
    expect(requests, hasLength(2));
    expect(
      requests.first,
      DeletionRequest(
        const [SelectedTrack(uuid: 'm2', baseRevision: 8)],
        details: const {
          'm2': [
            'Format: MP3',
            'Bitrate: 320 kbps',
            'Duration: 3:05',
            'Album: Hive',
            'Added: 14 Mar 2026',
          ],
        },
        mustRemain: const SelectedTrack(uuid: 'm1', baseRevision: 3),
      ),
    );
    expect(requests.last.tracks, const [
      SelectedTrack(uuid: 'm1', baseRevision: 3),
    ]);
    expect(
      requests.last.mustRemain,
      const SelectedTrack(uuid: 'm2', baseRevision: 8),
    );
  });
}

void _offerTests() {
  test('Delete is offered only online, on a server that allows it', () async {
    final h = await DuplicatesHarness.opened();
    await h.offers((state) => state.offersDelete && state.canDelete);
    h.goOffline();
    expect(h.copies.offersDelete, isFalse);
    _expectOff(h);
    h.goOnline();
    await h.offers((state) => state.offersDelete && state.canDelete);
    h.serverAllowsDelete = false;
    await h.offers((state) => !state.offersDelete);
    _expectOff(h);
  });

  test('Delete is off for every pair until the unfinished deletions of the '
      'server were read', () async {
    final h = DuplicatesHarness()..deletions.readsUnfinished = false;
    await h.open();
    await h.shows((state) => state.pair != null);
    await h.offers((state) => state.offersDelete);
    await pumpEventQueue();
    _expectOff(h);
    await h.goTo('f');
    await h.container.pump();
    expect(h.copies.copies.keys, ['f1', 'f2']);
    expect(h.copies.canDelete, isFalse);

    h.deletions.readsUnfinished = true;
    h.goOffline();
    await h.container.pump();
    h.goOnline();
    await h.offers((state) => state.canDelete);
    // They stay known when a later read fails.
    h.deletions.readsUnfinished = false;
    h.goOffline();
    await h.container.pump();
    h.goOnline();
    await h.offers((state) => state.offersDelete);
    await pumpEventQueue();
    expect(h.copies.canDelete, isTrue);
  });

  test('Retry asks again for the unfinished deletions that could not be '
      'read', () async {
    final h = DuplicatesHarness()..deletions.readsUnfinished = false;
    await h.open();
    await h.offers((state) => state.offersDelete);
    await pumpEventQueue();
    _expectOff(h);

    h.deletions.readsUnfinished = true;
    h.commands.retry();
    await h.offers((state) => state.canDelete);
  });

  test('a deletion that was handed over since the page was drawn stops a press '
      'of Delete', () async {
    final h = await DuplicatesHarness.opened();
    await h.offers((state) => state.canDelete);
    final commands = h.copyCommands;
    h.deletions.put([
      const DeleteJob(
        operationUuid: 'op-1',
        phase: DeleteJobPhase.submitting,
        targets: [DeletionTargetDto(uuidId: 'm1', baseRevision: 1)],
      ),
    ]);
    commands
      ..pressDelete('m2')
      ..pressDelete('m1');
    expect(h.destinations, isEmpty);
  });
}

Future<DeleteJobsHarness> _deletions() async {
  final deletions = await DeleteJobsHarness.create();
  addTearDown(deletions.dispose);
  await deletions.verify();
  return deletions;
}

/// Neither copy of m can be deleted, and the last deletion reads [status];
/// another pair can.
Future<void> _expectHeld(DuplicatesHarness h, String status) async {
  await h.offers((state) => state.offersDelete && state.deleteStatus == status);
  _expectOff(h);
  await h.goTo('f');
  await h.offers((state) => state.canDelete);
  expect(h.copies.deleteStatus, isNull);
}

void _handedOverTests() {
  test('while the deletion of one copy is sent neither can be '
      'deleted', () async {
    final deletions = await _deletions();
    deletions.api.onCreateJob = (_) => Completer<DeletionJobDto>().future;
    final h = await DuplicatesHarness.opened(manager: deletions.manager);
    await h.offers((state) => state.canDelete);
    await deletions.submitAll([('m2', 1)]);
    await _expectHeld(h, 'Sending to the server');
  });

  for (final (jobStatus, itemStatus, status) in [
    ('running', 'running', 'Deleting'),
    ('succeeded', 'deleted', 'Deleted'),
  ]) {
    test('neither copy can be deleted when the deletion of one has '
        '$jobStatus', () async {
      final deletions = await _deletions();
      final h = await DuplicatesHarness.opened(manager: deletions.manager);
      await h.offers((state) => state.canDelete);
      deletions.api.onCreateJob = (_) async => DeletionJobDto.fromJson(
        deletionJobJson('op-1', [
          deletionItemJson('m2', status: itemStatus),
        ], status: jobStatus),
      );
      await deletions.submitAll([('m2', 1)]);
      await _expectHeld(h, status);
    });
  }

  for (final isRestarted in [false, true]) {
    test(
      'neither copy can be deleted when the answer was lost'
      '${isRestarted ? ', also right after a restart of the app' : ''}',
      () async {
        final deletions = await _deletions();
        deletions.api.onCreateJob = (_) async =>
            throw NetworkException('timeout', attemptsMade: 1);
        await deletions.submitAll([('m2', 1)]);
        await deletions.settlePass();
        if (isRestarted) {
          await deletions.manager.quiesce();
          deletions.manager = deletions.build();
        }
        final h = await DuplicatesHarness.opened(manager: deletions.manager);
        await _expectHeld(
          h,
          'Checking with the server: the answer was lost. It will not be sent '
          'again until the answer is known.',
        );
      },
    );
  }

  test('neither copy can be deleted when another device deletes '
      'one', () async {
    final deletions = await _deletions();
    deletions.api
      ..serverJobs['other'] = deletionJobJson('other', [deletionItemJson('m2')])
      ..onListUnfinished = (_, _) async => DeletionJobPageDto(
        jobs: [
          DeletionJobSummaryDto.fromJson(const {
            'operation_uuid': 'other',
            'created_at': 10,
            'status': 'pending',
            'item_count': 1,
            'state_counts': {'pending': 1},
          }),
        ],
        nextAfter: null,
      );
    final h = await DuplicatesHarness.opened(manager: deletions.manager);
    await _expectHeld(h, 'Waiting to be deleted');
  });
}

void _freedTests() {
  for (final (name, answer, status) in [
    (
      'a refused deletion',
      () => throw apiError(409, 'track_pending_deletion', retryable: false),
      'A track in this request is already being deleted. Nothing was deleted.',
    ),
    (
      'one that ended without deleting the copy',
      () => DeletionJobDto.fromJson(
        deletionJobJson('op-1', [
          deletionItemJson('m2', status: 'busy'),
        ], status: 'failed'),
      ),
      'Not deleted: the server was working on it',
    ),
  ]) {
    test('$name frees both copies and says so', () async {
      final deletions = await _deletions();
      final h = await DuplicatesHarness.opened(manager: deletions.manager);
      final answered = Completer<void>();
      deletions.api.onCreateJob = (_) async {
        await answered.future;
        return answer();
      };
      await deletions.submitAll([('m2', 1)]);
      await h.offers((state) => state.offersDelete && !state.canDelete);
      _expectOff(h);
      answered.complete();
      await h.offers((state) => state.canDelete);
      expect(h.copies.deleteStatus, status);
      h.copyCommands.pressDelete('m1');
      expect(h.destinations, hasLength(1));
    });
  }
}
