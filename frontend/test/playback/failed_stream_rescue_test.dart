import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/providers/offline_mode_provider.dart';

import '../helpers/running_queue.dart';

void main() => _aFailedStreamAndAFailedServerCheck();

void _aFailedStreamAndAFailedServerCheck() {
  group('a stream that failed, then a check of the server that fails', () {
    test('plays the next download while the app stays online', () async {
      final queue = await RunningQueue.create(
        ['a', 'b', 'c'],
        downloaded: ['c'],
      );
      await queue.start(['a', 'b', 'c'], at: 'a');
      final heard = queue.nextTask('source failure');
      queue.engine.emitSourceFailure();
      await (await heard).settled;
      await queue.settled();
      expect(queue.shown.$1, 'a', reason: 'the server gave no answer');
      final seeds = queue.engine.seedCalls.length;

      final after = queue.gate.probeSequence;
      final check = queue.gate.gate.startConnection('http://s');
      final probe = await queue.gate.nextProbe(after: after, url: 'http://s');
      probe.fail(StateError('no answer'));
      await check;
      await queue.container.pump();
      await queue.settled();

      expect(queue.shown, ('c', Duration.zero, true));
      expect(queue.engine.seedCalls, hasLength(seeds + 1));
      expect(queue.container.read(offlineModeProvider), isFalse);
    });
  });
}
