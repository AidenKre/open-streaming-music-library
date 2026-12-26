// An edit of the queue that was stored while a step after it failed: the
// engine still comes to hold what the store does.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/playback/playback_issue_bus.dart';
import 'package:frontend/playback/playback_requests.dart';

import '../helpers/run_async_until.dart';
import '../helpers/running_queue.dart';

void main() {
  _addedTests();
  _failsAgainTests();
  _endedTests();
  _startRefusedTests();
  _removedTests();
}

final _failures = <String, void Function(RunningQueue queue)>{
  'a read': (queue) => queue.failMetadataReadAfterAdd(),
  'the engine': (queue) =>
      queue.engine.replaceFutureEntriesError = StateError('no insert'),
};

void _addedTests() {
  for (final position in EnqueuePosition.values) {
    for (final MapEntry(key: name, value: fail) in _failures.entries) {
      test('${position.name}: an added track is loaded behind the playing one '
          'although $name failed after the add', () async {
        final queue = await RunningQueue.create(['a', 'b', 'c', 'x']);
        await queue.start(['a', 'b', 'c'], at: 'a');
        final issues = queue.collectIssues();
        fail(queue);

        await queue.submit(Enqueue(const ['x'], position));
        final stored = await queue.itemIds();
        expect(await queue.uuids(), ['a', 'x', 'b', 'c']);
        await turnsUntil(
          () => queue.state.queue.totalCount == 4,
          reason: 'the second try',
        );
        expect(queue.engine.loadedItemIds, stored);
        expect(issues, [isA<PlaybackTaskFailed>()]);
      });
    }
  }
}

void _failsAgainTests() {
  test('added tracks that could not be loaded at the second try either are '
      'loaded once the next entry begins to play', () async {
    final queue = await RunningQueue.create(['a', 'b', 'x', 'y']);
    await queue.start(['a', 'b'], at: 'a');
    await queue.addToQueue(['y']);
    final loaded = queue.engine.loadedItemIds;
    final issues = queue.collectIssues();
    queue.failMetadataReadAfterAdd(times: 2);

    await queue.addToQueue(['x']);
    await turnsUntil(() => issues.length == 2, reason: 'the second try');
    expect(queue.engine.loadedItemIds, loaded);

    final [_, y, _, _] = await queue.itemIds();
    await queue.moved(() async => queue.engine.playOnTo(y));
    expect(await queue.uuids(), ['a', 'y', 'x', 'b']);
    expect(queue.engine.loadedItemIds, await queue.itemIds());
    expect(queue.engine.currentUuid, 'y');
    expect(issues, hasLength(2));
  });
}

void _endedTests() {
  for (final (wait, plays) in const [
    (Duration.zero, true),
    (Duration(minutes: 1), false),
  ]) {
    test('a track added ${wait.inSeconds} s after the queue has ended becomes '
        'the current one although a read failed after the add, and '
        '${plays ? 'plays' : 'rests'}', () async {
      final queue = await RunningQueue.create(['a', 'x']);
      await queue.start(['a'], at: 'a');
      await queue.playToTheEnd();
      queue.clock.advance(wait);
      final playsBefore = queue.engine.playCalls;
      queue.failMetadataReadAfterAdd();

      await queue.moved(
        () => queue.submit(const Enqueue(['x'], EnqueuePosition.end)),
      );
      expect(queue.engine.currentUuid, 'x');
      expect(queue.engine.playCalls, playsBefore + (plays ? 1 : 0));
      await queue.expectLoadedAsStored();
    });
  }
}

void _startRefusedTests() {
  test('of two tracks added after the queue has ended the first stays the '
      'current one although a read and then its start failed', () async {
    final queue = await RunningQueue.create(['a', 'x', 'y']);
    await queue.start(['a'], at: 'a');
    await queue.playToTheEnd();
    final issues = queue.collectIssues();
    queue.failMetadataReadAfterAdd();
    queue.engine.playError = StateError('no start');

    await queue.moved(() => queue.addToQueue(['x', 'y']));
    expect(await queue.uuids(), ['a', 'x', 'y']);
    expect(queue.engine.currentUuid, 'x');
    expect(issues, hasLength(2));
    await queue.expectLoadedAsStored();
  });
}

void _removedTests() {
  test('a removed track is not loaded any more although the engine refused to '
      'drop it at first', () async {
    final queue = await RunningQueue.create(['a', 'b', 'c']);
    await queue.start(['a', 'b', 'c'], at: 'a');
    final issues = queue.collectIssues();
    queue.engine.removeItemError = StateError('no removal');

    await queue.player.removeFromQueue((await queue.itemIds())[1]);
    await turnsUntil(
      () => queue.state.queue.totalCount == 2,
      reason: 'the second try',
    );
    expect(await queue.uuids(), ['a', 'c']);
    expect(queue.engine.loadedItemIds, await queue.itemIds());
    expect(issues, [isA<PlaybackTaskFailed>()]);
    await queue.expectLoadedAsStored();
  });
}
