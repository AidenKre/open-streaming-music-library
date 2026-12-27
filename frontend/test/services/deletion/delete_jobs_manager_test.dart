// A followed receipt that cannot be read reports its failure once: the pass
// does not read it again on the backoff ladder (only a person's Retry follows
// it again).
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/deletion/delete_jobs_manager.dart';

import '../../helpers/delete_jobs_harness.dart';

void main() {
  late DeleteJobsHarness h;
  setUp(() async {
    h = await DeleteJobsHarness.create();
    await h.verify();
  });
  tearDown(() => h.dispose());

  test('a followed receipt whose answer cannot be read is read once and '
      'reports its failure once', () async {
    h.api.onGetJob = (_) async => throw const FormatException('unreadable');
    final seen = <FollowFailed>[];
    final sub = h.manager.followFailed.listen(seen.add);
    addTearDown(sub.cancel);
    h.manager.follow('op-x');
    await h.settlePass();

    h.manager.request('test');
    await h.settlePass();
    h.manager.request('test');
    await h.settlePass();
    h.timers.fire();
    await h.settlePass();

    expect(h.api.callsOf('getJob'), ['getJob op-x']);
    expect(seen.map((f) => f.reason), [FollowFailure.unreadable]);
  });

  test('a followed receipt is reported as needing a connection when the app '
      'cannot learn what the server offers', () async {
    h.feature = null;
    final seen = <FollowFailed>[];
    final sub = h.manager.followFailed.listen(seen.add);
    addTearDown(sub.cancel);

    h.manager.follow('op-x');
    await h.settlePass();

    expect(seen, [
      (operationUuid: 'op-x', reason: FollowFailure.needsConnection),
    ]);
  });
}
