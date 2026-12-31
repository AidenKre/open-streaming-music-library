// What the player is made to do when the stored queue ahead has changed, and
// what becomes of its report that an entry cannot play.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/playback/audio_dependencies.dart';
import 'package:frontend/playback/loaded_queue.dart';
import 'package:frontend/playback/playback_engine.dart';
import 'package:frontend/playback/playback_requests.dart';

import '../helpers/running_queue.dart';

void main() {
  _addedTests();
  _movedTests();
  _leftEntryTests();
}

void _addedTests() {
  group('an added track', () {
    for (final position in EnqueuePosition.values) {
      test('${position.name}: an added track is inserted and no loaded one is '
          'taken out or added again', () async {
        final queue = await RunningQueue.create(['a', 'b', 'c', 'x']);
        await queue.start(['a', 'b', 'c'], at: 'a');
        final batches = queue.engine.addedBatches.length;

        await queue.submit(Enqueue(const ['x'], position));

        expect(queue.engine.removedItems, isEmpty);
        expect(
          [
            for (final batch in queue.engine.addedBatches.skip(batches))
              [for (final entry in batch) entry.uuidId],
          ],
          [
            ['x'],
          ],
        );
        expect(queue.engine.loadedItemIds, await queue.itemIds());
      });
    }
  });
}

/// Brings the engine of [queue], which plays `a`, up to the stored queue after
/// [edit] has changed it. Returns the tracks that were taken out of it.
Future<List<String>> _followed(
  RunningQueue queue,
  Future<void> Function(int sessionId, Map<String, int> ids) edit,
) async {
  final sessionId = queue.state.queue.sessionId!;
  final entries = await queue.entries();
  final ids = {for (final e in entries) e.uuidId: e.itemId};
  final removedBefore = queue.engine.removedItems.length;
  final loaded = LoadedQueue(
    queue.repo,
    queue.engine,
    queue.container.read(queueWindowProvider),
    queue.container.read(playbackTargetResolverProvider),
  );

  await edit(sessionId, ids);
  await loaded.refreshMetadata(sessionId);
  final playing = await queue.repo.getPlaybackEntryForItem(
    sessionId,
    ids['a']!,
  );
  await loaded.replaceFuture(sessionId, playing!);

  final uuidOf = {for (final MapEntry(:key, :value) in ids.entries) value: key};
  return [
    for (final itemId in queue.engine.removedItems.skip(removedBefore))
      uuidOf[itemId]!,
  ];
}

void _movedTests() {
  group('a changed order ahead', () {
    // From `abcde`: the order stored, and what alone has to leave the engine.
    for (final (order, takenOut) in const [
      ('aebcd', ['e']),
      ('acdeb', ['b']),
      ('abecd', ['e']),
      ('aecdb', ['e', 'b']),
    ]) {
      test('the order $order is what the engine holds, only '
          '${takenOut.join(' and ')} taken out for it', () async {
        final queue = await RunningQueue.create(['a', 'b', 'c', 'd', 'e']);
        await queue.start(['a', 'b', 'c', 'd', 'e'], at: 'a');

        final removed = await _followed(
          queue,
          (sessionId, ids) => queue.repo.replacePlayOrder(sessionId, [
            for (final uuid in order.split('')) ids[uuid]!,
          ]),
        );

        expect(removed, takenOut);
        expect(queue.engine.loadedItemIds, await queue.itemIds());
        expect(await queue.uuids(), order.split(''));
      });
    }

    test(
      'a track that has left the queue ahead is the only one taken out',
      () async {
        final queue = await RunningQueue.create(['a', 'b', 'c', 'd']);
        await queue.start(['a', 'b', 'c', 'd'], at: 'a');

        final removed = await _followed(
          queue,
          (sessionId, ids) => queue.repo.removeItems(sessionId, [ids['c']!]),
        );

        expect(removed, ['c']);
        expect(queue.engine.loadedItemIds, await queue.itemIds());
      },
    );
  });
}

/// Offline, with every track but `c` downloaded, and the queue `abcd`.
Future<(RunningQueue, List<int>)> _offlineAt(String uuid) async {
  final queue = await RunningQueue.create(
    ['a', 'b', 'c', 'd'],
    downloaded: ['a', 'b', 'd'],
    offline: true,
  );
  await queue.start(['a', 'b', 'c', 'd'], at: uuid);
  return (queue, await queue.itemIds());
}

void _leftEntryTests() {
  group('a report of an unavailable entry', () {
    test('offline, a track removed as the song ends leaves the report of the '
        'next one standing, and the downloaded one after it plays', () async {
      final (queue, [a, b, c, d]) = await _offlineAt('b');
      final plays = queue.engine.playCalls;

      await queue.moved(() async {
        final removal = queue.player.removeFromQueue(a);
        queue.engine.emitUnavailableAdvance(
          UnavailableAdvance(itemId: c, fromItemId: b),
        );
        await removal;
      });

      expect(queue.engine.currentItemId, d);
      expect(queue.engine.playCalls, plays + 1);
    });

    test(
      'a report from an entry that a skip has left since moves nothing',
      () async {
        final (queue, [a, b, _, d]) = await _offlineAt('a');
        await queue.moved(() => queue.player.skipToTrack(d));
        final sound = queue.sound();

        queue.engine.emitUnavailableAdvance(
          UnavailableAdvance(itemId: b, fromItemId: a),
        );
        // Behind the report in the player's lane.
        await queue.player.pause();
        await queue.settled();

        expect(queue.engine.seekedItems.length, sound.last);
        expect(queue.engine.currentItemId, d);
      },
    );
  });
}
