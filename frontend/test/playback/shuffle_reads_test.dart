// How much of the stored queue a press of Shuffle reads.
import 'package:flutter_test/flutter_test.dart';

import '../helpers/query_probes.dart';
import '../helpers/running_queue.dart';

void main() {
  test('Shuffle on and Shuffle off each read the whole queue once', () async {
    final uuids = [for (var i = 0; i < 400; i++) 't$i'];
    final read = RowCounter();
    final queue = await RunningQueue.create(uuids, interceptor: read);
    await queue.start(uuids, at: 't200');

    for (final shuffleOn in [true, false]) {
      read
        ..reset()
        ..counting = true;
      await queue.player.toggleShuffle();
      read.counting = false;
      await queue.settled();
      expect(queue.state.shuffle.shuffleOn, shuffleOn);
      // Once all 400, and what is loaded around the playing one.
      expect(read.rows, inInclusiveRange(400, 799), reason: '$shuffleOn');
    }
    expect(await queue.uuids(), uuids);
  });
}
