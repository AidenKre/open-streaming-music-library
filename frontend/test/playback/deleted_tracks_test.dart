import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/playback/playback_requests.dart';
import 'package:frontend/services/library_actions.dart';

import '../helpers/running_queue.dart';

void main() {
  _listsPlayedAfterADeletion();
  _shuffledStarts();
  _additionsAfterADeletion();
  _additionsWithNothingLeft();
}

/// A list of [uuids] that was read before a sync deleted [gone].
PlayOnceRead _listReadBefore(
  RunningQueue queue,
  List<String> uuids,
  List<String> gone, {
  int at = 0,
}) => PlayOnceRead(() async {
  await queue.syncDeletes(gone);
  return PlayList(uuids, at, const ListSource('search'));
});

/// Tracks that were read before a sync deleted [gone], added at [position].
EnqueueOnceRead _additionReadBefore(
  RunningQueue queue,
  List<String> uuids,
  List<String> gone,
  EnqueuePosition position,
) => EnqueueOnceRead(() async {
  await queue.syncDeletes(gone);
  return Enqueue(uuids, position);
});

void _listsPlayedAfterADeletion() {
  group('a list played after a sync deleted a track of it', () {
    test('queues the others, and Previous and Next reach both', () async {
      final queue = await RunningQueue.create(['a', 'b', 'c']);
      await queue.submit(_listReadBefore(queue, ['a', 'b', 'c'], ['b']));

      expect(await queue.uuids(), ['a', 'c']);
      expect(queue.state.queue.totalCount, 2);
      await queue.expectLoadedAsStored();

      await queue.player.skipNext();
      await queue.settled();
      expect(queue.shown, ('c', Duration.zero, true));
      await queue.player.skipPrevious();
      await queue.settled();
      expect(queue.shown.$1, 'a');

      // A list with nothing left starts no queue.
      final sound = queue.sound();
      final outcome = await queue.request(
        const PlayList(['b'], 0, ListSource('search')),
      );
      expect(outcome, const RejectedEmpty());
      expect(await queue.storedQueues(), ['ac']);
      expect(queue.sound(), sound);
      expect(queue.failures.errors, isEmpty);
    });

    const starts = [
      (
        name: 'the tapped track',
        list: ['a', 'b', 'c', 'd'],
        tapped: 2,
        gone: ['b'],
        queued: ['a', 'c', 'd'],
        place: 1,
      ),
      (
        name: 'the next one when the tapped one is gone',
        list: ['a', 'b', 'c', 'd'],
        tapped: 1,
        gone: ['b'],
        queued: ['a', 'c', 'd'],
        place: 1,
      ),
      (
        name: 'the last one when none follows the tapped one',
        list: ['a', 'b', 'c', 'd'],
        tapped: 3,
        gone: ['c', 'd'],
        queued: ['a', 'b'],
        place: 1,
      ),
      (
        name: 'the tapped one of a track that is listed twice',
        list: ['a', 'b', 'a', 'c'],
        tapped: 2,
        gone: ['b'],
        queued: ['a', 'a', 'c'],
        place: 1,
      ),
    ];
    for (final start in starts) {
      test('starts at ${start.name}', () async {
        final queue = await RunningQueue.create(['a', 'b', 'c', 'd']);
        await queue.submit(
          _listReadBefore(queue, start.list, start.gone, at: start.tapped),
        );

        expect(await queue.uuids(), start.queued);
        expect(queue.state.queue.totalCount, start.queued.length);
        expect(queue.state.queue.currentPlayPosition, start.place);
        expect(queue.shown.$1, start.queued[start.place]);
      });
    }
  });
}

void _shuffledStarts() {
  group('a shuffled start after a sync deleted a track of it', () {
    test('keeps the order of the tracks that are left', () async {
      final queue = await RunningQueue.create(['a', 'b', 'c', 'd']);
      await queue.submit(
        PlayOnceRead(() async {
          await queue.syncDeletes(['c']);
          return const PlayCollection(AlbumScope(artistId: 1, albumId: 1), [
            'a',
            'b',
            'c',
            'd',
          ], shuffle: ShuffleStart.random);
        }),
      );

      // With all four the order is a c d b.
      expect(await queue.uuids(), ['a', 'd', 'b']);
      expect(queue.shown.$1, 'a');
      expect(queue.state.queue.totalCount, 3);
    });

    test('shuffles every track behind the tapped one, shuffle on', () async {
      final queue = await RunningQueue.create(['a', 'b', 'c', 'd']);
      await queue.start(['a'], at: 'a');
      await queue.player.toggleShuffle();
      await queue.submit(
        _listReadBefore(queue, ['a', 'b', 'c', 'd'], ['a'], at: 1),
      );

      // Behind b, c and d change places.
      expect(await queue.uuids(), ['b', 'd', 'c']);
      expect(queue.shown.$1, 'b');
      expect(queue.state.queue.totalCount, 3);
    });
  });
}

void _additionsAfterADeletion() {
  group('tracks added after a sync deleted one of them', () {
    const orders = {
      EnqueuePosition.next: ['a', 'y', 'w', 'b'],
      EnqueuePosition.end: ['a', 'w', 'y', 'b'],
    };
    for (final MapEntry(key: position, value: order) in orders.entries) {
      test('are the others, at $position', () async {
        final queue = await RunningQueue.create(['a', 'b', 'w', 'x', 'y']);
        await queue.start(['a', 'b'], at: 'a');
        await queue.addToQueue(['w']);

        final accepted = await queue.submit(
          _additionReadBefore(queue, ['x', 'y'], ['x'], position),
        );

        expect(accepted.addition!.count, 1);
        expect(accepted.addition!.title, 'Track y');
        expect(await queue.uuids(), order);
        expect(queue.state.queue.totalCount, 4);
        final added = [
          for (final entry in await queue.entries())
            if (entry.uuidId == 'w' || entry.uuidId == 'y')
              entry.canonicalPosition,
        ];
        expect(added, [0, 1]);
        await queue.expectLoadedAsStored();
      });
    }
  });
}

void _additionsWithNothingLeft() {
  group('an addition with nothing left after a sync', () {
    for (final position in EnqueuePosition.values) {
      test('adds nothing and says so, at $position', () async {
        final queue = await RunningQueue.create(['a', 'b', 'x']);
        await queue.start(['a', 'b'], at: 'a');
        final stored = await queue.stored();
        final loaded = [...queue.engine.loadedItemIds];

        final outcome = await queue.request(
          _additionReadBefore(queue, ['x'], ['x'], position),
        );

        expect(outcome, const RejectedEmpty());
        expect(
          playbackOutcomeMessage(outcome),
          'Nothing to play here right now.',
        );
        expect(await queue.stored(), stored);
        expect(queue.engine.loadedItemIds, loaded);
        expect(queue.failures.errors, isEmpty);
      });
    }
  });
}
