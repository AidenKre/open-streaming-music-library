// Edits of the running queue during which the engine plays on to the next
// entry, after the rows were written and before they are committed.
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/playback/playback_requests.dart';

import '../helpers/running_queue.dart';

void main() {
  _removalTests();
  _additionTests();
  _titleTests();
  _manyStepsTests();
  _shuffleTests();
  _manyShufflesTests();
  _savedPlaceTests();
}

/// The queue `a`, which plays, then `x y` added by Play next, then `b c`.
Future<(RunningQueue, PlayNextReceipt)> _withTwoAdded() async {
  final queue = await RunningQueue.create(['a', 'b', 'c', 'x', 'y']);
  await queue.start(['a', 'b', 'c'], at: 'a');
  return (queue, await queue.playNext(['x', 'y']));
}

/// Expects the queue [uuids], in which [playing] plays, in the store, the
/// engine and the state.
Future<void> _expectQueue(
  RunningQueue queue,
  List<String> uuids, {
  required String playing,
}) async {
  await queue.settled();
  expect(await queue.uuids(), uuids);
  expect(queue.engine.currentUuid, playing);
  await queue.expectLoadedAsStored();
  final shown = queue.state;
  expect(shown.playback.currentTrack?.uuidId, playing);
  expect(shown.queue.currentItemId, queue.engine.currentItemId);
  expect(shown.queue.currentPlayPosition, uuids.indexOf(playing));
  expect(shown.queue.totalCount, uuids.length);
}

void _removalTests() {
  group('an entry that begins to play while its removal is written stays:', () {
    test('Clear', () async {
      final (queue, added) = await _withTwoAdded();
      queue.moveOnAsEditsAreWritten([added.itemIds.first]);

      final cleared = await queue.player.clearManual();
      await _expectQueue(queue, ['a', 'x', 'b', 'c'], playing: 'x');
      expect(cleared?.entries, [(itemId: added.itemIds.last, uuid: 'y')]);
    });

    test('Clear, when the last added one plays by then, clears '
        'nothing', () async {
      final (queue, added) = await _withTwoAdded();
      queue.moveOnAsEditsAreWritten(added.itemIds);

      expect(await queue.player.clearManual(), isNull);
      expect(await queue.uuids(), ['a', 'x', 'y', 'b', 'c']);
      expect(queue.engine.currentUuid, 'y');
      await queue.expectLoadedAsStored();
    });

    test('Undo of Play next', () async {
      final (queue, added) = await _withTwoAdded();
      queue.moveOnAsEditsAreWritten([added.itemIds.first]);

      await queue.player.undoPlayNext(added);
      await _expectQueue(queue, ['a', 'x', 'b', 'c'], playing: 'x');
    });

    test('Remove from queue', () async {
      final (queue, added) = await _withTwoAdded();
      final stored = await queue.stored();
      queue.moveOnAsEditsAreWritten([added.itemIds.first]);

      await queue.player.removeFromQueue(added.itemIds.first);
      await queue.settled();
      expect(await queue.stored(), stored);
      expect(queue.engine.currentUuid, 'x');
      await queue.expectLoadedAsStored();
    });
  });

  test('Remove from queue leaves the entry the engine has moved on to, before '
      'the player has heard of it, and takes out one ahead of it and one '
      'played', () async {
    final (queue, added) = await _withTwoAdded();
    final stored = await queue.stored();
    queue.engine.commitSilently(added.itemIds.first);

    await queue.player.removeFromQueue(added.itemIds.first);
    await queue.settled();
    expect(await queue.stored(), stored);
    await queue.expectLoadedAsStored();

    final [a, _, y, b, _] = await queue.itemIds();
    queue.moveOnAsEditsAreWritten([b]);
    await queue.player.removeFromQueue(y);
    await _expectQueue(queue, ['a', 'x', 'b', 'c'], playing: 'b');
    await queue.player.removeFromQueue(a);
    await _expectQueue(queue, ['x', 'b', 'c'], playing: 'b');
  });
}

void _additionTests() {
  group('tracks added while the next entry begins to play are ahead of '
      'it:', () {
    for (final position in EnqueuePosition.values) {
      test('an add at the ${position.name}', () async {
        final queue = await RunningQueue.create(['a', 'b', 'c', 'x', 'y']);
        await queue.start(['a', 'b', 'c'], at: 'a');
        queue.moveOnAsEditsAreWritten([(await queue.itemIds())[1]]);

        await queue.submit(Enqueue(const ['y', 'x'], position));
        await _expectQueue(queue, ['a', 'b', 'y', 'x', 'c'], playing: 'b');
      });
    }

    test('an Undo of Clear', () async {
      final (queue, _) = await _withTwoAdded();
      final cleared = await queue.player.clearManual();
      queue.moveOnAsEditsAreWritten([(await queue.itemIds())[1]]);

      await queue.player.restoreCleared(cleared!);
      await _expectQueue(queue, ['a', 'b', 'x', 'y', 'c'], playing: 'b');
    });

    test('an add during which two entries begin to play, one after the '
        'other', () async {
      final queue = await RunningQueue.create(['a', 'b', 'c', 'd', 'x']);
      await queue.start(['a', 'b', 'c', 'd'], at: 'a');
      final [_, b, c, _] = await queue.itemIds();
      queue.moveOnAsEditsAreWritten([b, c]);

      final receipt = await queue.playNext(['x']);
      await _expectQueue(queue, ['a', 'b', 'c', 'x', 'd'], playing: 'c');
      expect(receipt.itemIds, [(await queue.itemIds())[3]]);
      await queue.player.undoPlayNext(receipt);
      expect(await queue.uuids(), ['a', 'b', 'c', 'd']);
    });
  });
}

void _titleTests() {
  for (final (label, moveOn) in <(String, void Function(RunningQueue, int))>[
    ('waits for the store', (queue, id) => queue.moveOnAsNextWriteBegins(id)),
    ('is written', (queue, id) => queue.moveOnAsEditsAreWritten([id])),
  ]) {
    test('Play next names the track that begins to play while it '
        '$label', () async {
      final queue = await RunningQueue.create(['a', 'b', 'c', 'x']);
      await queue.start(['a', 'b', 'c'], at: 'a');
      moveOn(queue, (await queue.itemIds())[1]);

      final accepted = await queue.submit(
        const Enqueue(['x'], EnqueuePosition.next),
      );
      final addition = accepted.addition! as PlaysNext;
      expect(addition.title, 'Track x');
      expect(addition.playingTitle, 'Track b');
      expect(await queue.uuids(), ['a', 'b', 'x', 'c']);
    });
  }
}

void _manyStepsTests() {
  for (final shuffle in const [false, true]) {
    test('over many edits with shuffle ${shuffle ? 'on' : 'off'}, each while '
        'the next entry begins to play, that one stays and no added track '
        'lands behind it', () async {
      final main = [for (var i = 0; i < 12; i++) 'm$i'];
      final queue = await RunningQueue.create([...main, ...sixtyTracks]);
      await queue.start(main, at: 'm0');
      if (shuffle) await queue.player.toggleShuffle();
      final random = Random(5);
      var at = 0;
      ClearedQueue? cleared;
      PlayNextReceipt? receipt;

      for (var step = 0; step < 40; step++) {
        final before = await queue.itemIds();
        if (at + 1 >= before.length) break;
        final next = before[at + 1];
        queue.moveOnAsEditsAreWritten([next]);
        var added = const <String>[];
        switch (random.nextInt(6)) {
          case 0 || 1:
            added = sixtyTracks.sublist(step, step + 3);
            receipt = await queue.playNext(added);
          case 2:
            added = sixtyTracks.sublist(step, step + 2);
            await queue.addToQueue(added);
          case 3:
            cleared = await queue.player.clearManual();
          case 4 when receipt != null:
            await queue.player.undoPlayNext(receipt);
          case 5 when cleared != null:
            await queue.player.restoreCleared(cleared);
          default:
            await queue.player.removeFromQueue(next);
        }
        queue.engine.commitSilently(next);
        await queue.settled();

        final after = await queue.itemIds();
        final reason = 'step $step';
        expect(after.take(at + 2), before.take(at + 2), reason: reason);
        at++;
        final ahead = (await queue.uuids()).skip(at + 1);
        expect(ahead, containsAll(added), reason: reason);
        final knownIds = before.toSet();
        final newAt = after.indexWhere((id) => !knownIds.contains(id));
        expect(newAt == -1 || newAt > at, isTrue, reason: reason);
        await queue.expectLoadedAsStored();
        queue.forgetMoves();
      }
    });
  }
}

/// When the engine can play on to the next entry around a press of Shuffle.
final _moments = <String, void Function(RunningQueue queue, int itemId)>{
  'before the player has heard of it': (queue, id) =>
      queue.engine.commitSilently(id),
  'while the order is written': (queue, id) =>
      queue.moveOnAsEditsAreWritten([id]),
  'after the order was written': (queue, id) =>
      queue.moveOnAsNextEntryIsRead(id),
};

void _shuffleTests() {
  for (final MapEntry(key: moment, value: moveOn) in _moments.entries) {
    test('Shuffle leaves an entry playing that began $moment, and shuffles '
        'only what follows it', () async {
      final queue = await RunningQueue.create(['a', 'b', 'c', 'd', 'e']);
      await queue.start(['a', 'b', 'c', 'd', 'e'], at: 'a');
      final seeds = queue.engine.seedCalls.length;
      moveOn(queue, (await queue.itemIds())[1]);

      await queue.player.toggleShuffle();
      await _expectQueue(queue, ['a', 'b', 'd', 'e', 'c'], playing: 'b');
      expect(queue.state.shuffle.shuffleOn, isTrue);
      expect(queue.engine.seedCalls, hasLength(seeds));
      expect(queue.engine.seekedItems, isEmpty);
    });

    test('Shuffle off leaves an entry playing that began $moment', () async {
      final queue = await RunningQueue.create(['a', 'b', 'c', 'd', 'e']);
      await queue.start(['a', 'b', 'c', 'd', 'e'], at: 'a');
      await queue.player.toggleShuffle();
      expect(await queue.uuids(), ['a', 'c', 'd', 'e', 'b']);
      moveOn(queue, (await queue.itemIds())[1]);

      await queue.player.toggleShuffle();
      await _expectQueue(queue, ['a', 'b', 'c', 'd', 'e'], playing: 'c');
      expect(queue.state.shuffle.shuffleOn, isFalse);
    });
  }
}

void _manyShufflesTests() {
  test('over many presses of Shuffle, each around the moment the next entry '
      'begins to play, that one plays on and no entry is lost', () async {
    final queue = await RunningQueue.create(sixtyTracks);
    await queue.start(sixtyTracks, at: 'f0');
    final random = Random(3);
    final moments = _moments.values.toList();

    for (var step = 0; step < 30; step++) {
      final before = await queue.itemIds();
      final at = before.indexOf(queue.engine.currentItemId!);
      if (at + 1 >= before.length) break;
      final next = before[at + 1];
      moments[random.nextInt(moments.length)](queue, next);
      await queue.player.toggleShuffle();
      await queue.settled();
      queue.forgetMoves();

      final reason = 'step $step';
      final after = await queue.itemIds();
      expect(queue.engine.currentItemId, next, reason: reason);
      expect(queue.state.queue.currentItemId, next, reason: reason);
      expect(after.toSet(), before.toSet(), reason: reason);
      if (queue.state.shuffle.shuffleOn) {
        expect(after.take(at + 2), before.take(at + 2), reason: reason);
      } else {
        expect(after, [...after]..sort(), reason: reason);
      }
      await queue.expectLoadedAsStored();
    }
  });
}

void _savedPlaceTests() {
  final edits = <String, Future<void> Function(RunningQueue queue)>{
    'Add to queue': (queue) => queue.addToQueue(['x']),
    'Play next': (queue) => queue.playNext(['x']),
    'Remove from queue': (queue) async =>
        queue.player.removeFromQueue((await queue.itemIds()).last),
    'Shuffle': (queue) => queue.player.toggleShuffle(),
  };
  for (final MapEntry(key: name, value: edit) in edits.entries) {
    test('$name that is the first to show the next track saves it as the place '
        'at once', () async {
      final queue = await RunningQueue.create(['a', 'b', 'c', 'x']);
      await queue.start(['a', 'b', 'c'], at: 'a');
      await queue.playTo(const Duration(seconds: 30));
      queue.engine.commitSilently((await queue.itemIds())[1]);

      await edit(queue);
      await queue.settled();
      expect(queue.state.playback.currentTrack?.uuidId, 'b');
      expect(await queue.storedPlace(), ('b', 0));
    });
  }
}
