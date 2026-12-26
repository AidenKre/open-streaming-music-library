import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/playback/playback_requests.dart';

import '../helpers/running_queue.dart';

void main() {
  _shutDownTest();
}

void _shutDownTest() {
  test('from its start a shutdown refuses to play, and every call ends once '
      'the sound has stopped', () async {
    final queue = await RunningQueue.create(['a', 'b', 'x']);
    await queue.start(['a', 'b'], at: 'a');
    final engine = queue.engine;
    final (plays, seeds) = (engine.playCalls, engine.seedCalls.length);
    final sound = engine.heldStop = Completer<void>();
    final ended = <String>[];

    final first = queue.player.quiesce();
    final second = queue.player.quiesce();
    final bothEnded = Future.wait([
      first.then((_) => ended.add('first')),
      second.then((_) => ended.add('second')),
    ]);
    final outcome = await queue.request(
      const PlayList(['x'], 0, ListSource('search')),
    );
    await queue.player.resume();
    await pumpEventQueue();
    expect(outcome, isA<Superseded>());
    expect((engine.playCalls, engine.seedCalls.length), (plays, seeds));
    expect(await queue.storedQueues(), ['ab']);
    expect(engine.heldStop, isNull, reason: 'the stop was asked for');
    expect(engine.wantsPlaying, isTrue, reason: 'the sound has yet to stop');
    expect(ended, isEmpty);

    sound.complete();
    await bothEnded;
    expect(engine.wantsPlaying, isFalse);
    await queue.player.quiesce();
    await queue.player.resume();
    expect((engine.stopCalls, engine.playCalls), (1, plays));
  });
}
