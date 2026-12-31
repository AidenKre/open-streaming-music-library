// A failed load that the player hears of once the track was loaded again.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/playback/playback_issue_bus.dart';

import '../helpers/running_queue.dart';

void main() {
  test('the failure of an earlier load of the track is ignored, that of the '
      'latest one is handled', () async {
    final queue = await RunningQueue.create(['a', 'b']);
    await queue.start(['a', 'b'], at: 'a');
    final earlier = queue.engine.seedRevision;
    await queue.player.stop();
    await queue.player.resume();
    await queue.settled();
    expect(queue.engine.seedRevision, isNot(earlier));
    final issues = queue.collectIssues();

    queue.engine.emitLoadFailure(ofSeed: earlier);
    await pumpEventQueue();
    await queue.settled();
    expect(issues, isEmpty);

    queue.engine.emitLoadFailure();
    await pumpEventQueue();
    await queue.settled();
    final failed = issues.whereType<PlaybackSourceFailed>().single;
    expect(failed.trackUuid, 'a');
  });
}
