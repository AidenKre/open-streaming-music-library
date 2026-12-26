// The copy that must remain is part of the confirmed deletion: it is frozen
// with it and goes with every send of it.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';

import '../../helpers/delete_jobs_harness.dart';

void main() {
  _lostAnswerTests();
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
