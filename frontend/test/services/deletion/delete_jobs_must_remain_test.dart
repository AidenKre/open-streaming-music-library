// The copy that must remain is part of the confirmed deletion: it is frozen
// with it and goes with every send of it.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/models/dto/library_tools_dtos.dart';
import 'package:frontend/services/deletion/delete_job.dart';
import 'package:frontend/services/deletion/deletion_text.dart';

import '../../helpers/delete_jobs_harness.dart';

void main() {
  _lostAnswerTests();
  _refusalTests();
}

void _lostAnswerTests() => group('a deletion that keeps another copy,', () {
  test('which the server never got, is sent again with the copy that must '
      'remain', () async {
    final h = await DeleteJobsHarness.create();
    addTearDown(h.dispose);
    await h.verify();
    final store = h.api.onCreateJob;
    h.api.onCreateJob = (_) async =>
        throw NetworkException('dropped', attemptsMade: 1);
    final preview = await h.preview([('a', 5)]);
    await h.manager.submit(preview, confirmedCount: 1, mustRemain: 'k');
    await h.pump();

    h.api.onCreateJob = store;
    h.timers.fire();
    await h.pump();

    const frozen =
        '{"operation_uuid":"op-1",'
        '"targets":[{"uuid_id":"a","base_revision":5}],'
        '"confirmed_count":1,'
        '"must_remain":"k"}';
    expect(h.api.createBodies, [frozen, frozen]);
    expect(h.api.calls.where((c) => !c.startsWith('preview')).take(3), [
      'createJob op-1',
      'getJob op-1',
      'createJob op-1',
    ]);
  });
});

void _refusalTests() => group('a track that the server kept', () {
  test('because the other copy does not stay says so', () {
    final item = DeleteJobItem.fromDto(
      const DeletionJobItemDto(
        uuidId: 'a',
        baseRevision: 3,
        status: 'failed',
        error: 'other_copy_gone',
        tombstoneRevision: null,
        details: [],
      ),
    );
    expect(
      deleteItemOutcomeText(item),
      'Not deleted: the other copy is gone or is being deleted, so this one '
      'was kept',
    );
  });
});
