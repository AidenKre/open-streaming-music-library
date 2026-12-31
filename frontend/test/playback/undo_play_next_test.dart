import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/playback/playback_issue_bus.dart';
import 'package:frontend/playback/playback_requests.dart';

import '../helpers/running_queue.dart';

void main() {
  _additionTests();
  _repeatOneTests();
  _unreadTitleTests();
  _storedEditTests();
  _startedTests();
  _restoreTests();
  _keptTests();
  _staleTests();
  _windowTests();
  _manyStepsTests();
}

void _additionTests() {
  test('a Play next into a running queue answers with the entries it added '
      'and the titles', () async {
    final queue = await RunningQueue.create(['a', 'b', 'x', 'y']);
    await queue.start(['a', 'b'], at: 'a');
    final sessionId = queue.state.queue.sessionId!;

    final several = await queue.submit(
      const Enqueue(['y', 'x', 'y'], EnqueuePosition.next),
    );
    expect(await queue.uuids(), ['a', 'y', 'x', 'y', 'b']);
    expect(
      several.addition,
      PlaysNext(
        PlayNextReceipt(
          sessionId: sessionId,
          itemIds: (await queue.itemIds()).sublist(1, 4),
        ),
        playingTitle: 'Track a',
      ),
    );

    final one = await queue.submit(const Enqueue(['x'], EnqueuePosition.next));
    expect(
      one.addition,
      PlaysNext(
        PlayNextReceipt(
          sessionId: sessionId,
          itemIds: [(await queue.itemIds())[1]],
        ),
        title: 'Track x',
        playingTitle: 'Track a',
      ),
    );
  });

  test('an Add to queue into a running queue answers with the count and the '
      'title of a single track', () async {
    final queue = await RunningQueue.create(['a', 'b', 'x', 'y']);
    await queue.start(['a', 'b'], at: 'a');

    final several = await queue.submit(
      const Enqueue(['x', 'y'], EnqueuePosition.end),
    );
    expect(several.addition, const AddedToQueue(count: 2));
    final one = await queue.submit(const Enqueue(['y'], EnqueuePosition.end));
    expect(one.addition, const AddedToQueue(count: 1, title: 'Track y'));
  });

  test('offline the answer counts only the tracks that can play', () async {
    final queue = await RunningQueue.create(['a', 'x', 'y', 'z']);
    await queue.download('a');
    await queue.download('y');
    queue.goOffline();
    await queue.start(['a'], at: 'a');

    final next = await queue.submit(
      const Enqueue(['x', 'y', 'z'], EnqueuePosition.next),
    );
    final addition = next.addition! as PlaysNext;
    expect((addition.count, addition.title), (1, 'Track y'));
    final last = await queue.submit(
      const Enqueue(['x', 'y', 'z'], EnqueuePosition.end),
    );
    expect(last.addition, const AddedToQueue(count: 1, title: 'Track y'));
  });
}

void _repeatOneTests() {
  test('a Play next says whether Repeat one holds its entries back', () async {
    final queue = await RunningQueue.create(['a', 'b', 'x']);
    await queue.start(['a', 'b'], at: 'a');
    Future<bool> waits() async {
      final added = await queue.submit(
        const Enqueue(['x'], EnqueuePosition.next),
      );
      return (added.addition! as PlaysNext).waitsForRepeatOne;
    }

    final player = queue.container.read(queuePlayerProvider.notifier);
    await player.cycleQueueRepeatMode();
    expect(await waits(), isFalse, reason: 'Repeat all');
    await player.cycleQueueRepeatMode();
    expect(await waits(), isTrue, reason: 'Repeat one');
  });
}

void _unreadTitleTests() {
  for (final position in EnqueuePosition.values) {
    test('${position.name} adds nothing when the title cannot be read, so a '
        'second try adds the track once', () async {
      final queue = await RunningQueue.create(['a', 'x']);
      await queue.start(['a'], at: 'a');
      final stored = await queue.stored();
      final loaded = queue.engine.loadedItemIds;
      final add = Enqueue(const ['x'], position);
      queue.failNextTitleRead();

      final failed = await queue.container
          .read(playbackRequestsProvider)
          .submit(add);
      expect(failed, isA<Failed>());
      expect(await queue.stored(), stored);
      expect(queue.engine.loadedItemIds, loaded);

      final added = await queue.submit(add);
      expect(added.addition?.title, 'Track x');
      expect(await queue.uuids(), ['a', 'x']);
      await queue.expectLoadedAsStored();
    });
  }
}

void _storedEditTests() {
  for (final position in EnqueuePosition.values) {
    test('${position.name}: an add that was stored is accepted when a read '
        'after it fails, and reports the failure', () async {
      final queue = await RunningQueue.create(['a', 'x']);
      await queue.start(['a'], at: 'a');
      final version = queue.state.queue.queueVersion;
      final issues = queue.collectIssues();
      queue.failMetadataReadAfterAdd();

      final accepted = await queue.submit(Enqueue(const ['x'], position));
      expect(accepted.addition, isNotNull);
      expect(issues, [isA<PlaybackTaskFailed>()]);
      expect(await queue.uuids(), ['a', 'x']);
      final now = queue.state.queue.queueVersion;
      expect(now, greaterThan(version), reason: 'lists reload');
    });

    for (final (label, fail) in <(String, void Function(RunningQueue))>[
      ('a read', (queue) => queue.failMetadataReadAfterAdd()),
      (
        'the move to the added track',
        (queue) => queue.engine.seekToItemError = StateError('no seek'),
      ),
    ]) {
      test('${position.name} after the queue has ended is accepted when $label '
          'fails once, and the added track plays', () async {
        final queue = await RunningQueue.create(['a', 'x', 'y']);
        await queue.start(['a'], at: 'a');
        await queue.playToTheEnd();
        final issues = queue.collectIssues();
        fail(queue);

        late Accepted accepted;
        await queue.moved(() async {
          accepted = await queue.submit(Enqueue(const ['x'], position));
        });
        expect(accepted.addition, isNull);
        expect(issues, [isA<PlaybackTaskFailed>()]);
        expect(await queue.uuids(), ['a', 'x']);
        expect(queue.engine.currentUuid, 'x');

        final next = await queue.submit(Enqueue(const ['y'], position));
        expect(next.addition, isNotNull, reason: 'the end was left');
        expect(await queue.uuids(), ['a', 'x', 'y']);
        expect(queue.engine.currentUuid, 'x');
        expect(issues, hasLength(1));
      });
    }
  }

  test(
    'a removal that was stored reports a read that fails after it',
    () async {
      final queue = await RunningQueue.create(['a', 'b', 'c']);
      await queue.start(['a', 'b', 'c'], at: 'a');
      final version = queue.state.queue.queueVersion;
      final issues = queue.collectIssues();
      queue.failMetadataReadAfterRemoval();

      await queue.player.removeFromQueue((await queue.itemIds())[1]);
      await pumpEventQueue();
      expect(issues, [isA<PlaybackTaskFailed>()]);
      expect(await queue.uuids(), ['a', 'c']);
      expect(queue.engine.loadedItemIds, await queue.itemIds());
      final now = queue.state.queue.queueVersion;
      expect(now, greaterThan(version), reason: 'lists reload');
    },
  );
}

void _startedTests() {
  for (final position in EnqueuePosition.values) {
    test('the first ${position.name} starts the queue and answers with no '
        'addition, the second one with one', () async {
      final queue = await RunningQueue.create(['a', 'x']);
      final first = await queue.submit(Enqueue(const ['a'], position));
      expect(queue.state.playback.currentTrack?.uuidId, 'a');
      expect(first.addition, isNull);

      final second = await queue.submit(Enqueue(const ['x'], position));
      expect(second.addition, isNotNull);
    });

    for (final (label, wait) in const [
      ('just', Duration.zero),
      ('long', Duration(minutes: 1)),
    ]) {
      test('${position.name} $label after the queue has ended answers with no '
          'addition, before that with one', () async {
        final queue = await RunningQueue.create(['a', 'x', 'y']);
        await queue.start(['a'], at: 'a');
        final running = await queue.submit(Enqueue(const ['x'], position));
        expect(running.addition, isNotNull);

        await queue.skipNext();
        await queue.playToTheEnd();
        queue.clock.advance(wait);
        late Accepted ended;
        await queue.moved(() async {
          ended = await queue.submit(Enqueue(const ['y'], position));
        });
        expect(queue.state.playback.currentTrack?.uuidId, 'y');
        expect(ended.addition, isNull);
      });
    }
  }
}

void _restoreTests() {
  for (final (shuffle, added, restored) in const [
    (
      false,
      ['a', 'b', 'x', 'y', 'm', 'c', 'd', 'e'],
      ['a', 'b', 'm', 'c', 'd', 'e'],
    ),
    (
      true,
      ['a', 'b', 'x', 'y', 'm', 'd', 'e', 'c'],
      ['a', 'b', 'm', 'd', 'e', 'c'],
    ),
  ]) {
    test('with shuffle ${shuffle ? 'on' : 'off'} an Undo gives back the queue '
        'as it was and playback goes on', () async {
      final queue = await RunningQueue.create([
        ...['a', 'b', 'c', 'd', 'e', 'm', 'x', 'y'],
      ]);
      await queue.start(['a', 'b', 'c', 'd', 'e'], at: 'b');
      if (shuffle) await queue.player.toggleShuffle();
      await queue.addToQueue(['m']);
      final stored = await queue.stored();
      final shown = queue.state.queue;

      final receipt = await queue.playNext(['x', 'y']);
      expect(await queue.uuids(), added);
      final version = queue.state.queue.queueVersion;
      final sound = queue.sound();

      await queue.player.undoPlayNext(receipt);
      expect(await queue.uuids(), restored);
      expect(await queue.stored(), stored);
      expect(queue.sound(), sound);
      await queue.expectLoadedAsStored();

      final now = queue.state.queue;
      expect(now.currentItemId, shown.currentItemId);
      expect((now.currentPlayPosition, now.totalCount), (1, 6));
      expect(now.queueVersion, greaterThan(version), reason: 'lists reload');
    });
  }

  test('an Undo takes the entries of its own Play next, not others of the '
      'same track', () async {
    final queue = await RunningQueue.create(['a', 'b', 'c']);
    await queue.start(['a', 'b', 'c'], at: 'a');
    await queue.playNext(['c']);
    final before = await queue.itemIds();

    final second = await queue.playNext(['c']);
    expect(await queue.uuids(), ['a', 'c', 'c', 'b', 'c']);
    await queue.player.undoPlayNext(second);
    expect(await queue.itemIds(), before);
    await queue.expectLoadedAsStored();
  });

  test('an Undo moves none of the entries that stay', () async {
    final queue = await RunningQueue.create(['a', 'b', 'c', 'x', 'y']);
    await queue.start(['a', 'b', 'c'], at: 'b');
    await queue.playNext(['x']);
    final receipt = await queue.playNext(['y']);
    final first = (await queue.itemIds()).first;
    await queue.moved(() => queue.player.skipToTrack(first));
    expect(await queue.uuids(), ['a', 'b', 'y', 'x', 'c']);

    await queue.player.undoPlayNext(receipt);
    expect(await queue.uuids(), ['a', 'b', 'x', 'c']);
    await queue.expectLoadedAsStored();
  });
}

void _keptTests() {
  test('played, playing and already removed entries do not keep the others '
      'of an Undo in the queue', () async {
    final queue = await RunningQueue.create(['a', 'b', 'w', 'x', 'y', 'z']);
    await queue.start(['a', 'b'], at: 'a');
    final receipt = await queue.playNext(['x', 'y', 'w', 'z']);
    await queue.player.removeFromQueue((await queue.itemIds())[3]);
    await queue.skipNext();
    await queue.skipNext();
    expect(await queue.uuids(), ['a', 'x', 'y', 'z', 'b']);
    final sound = queue.sound();

    await queue.player.undoPlayNext(receipt);
    expect(await queue.uuids(), ['a', 'x', 'y', 'b']);
    expect(queue.state.playback.currentTrack?.uuidId, 'y');
    expect(queue.sound(), sound);
    await queue.expectLoadedAsStored();
  });

  test('an entry that a skip under way makes the playing one stays', () async {
    final queue = await RunningQueue.create(['a', 'b', 'x']);
    await queue.start(['a', 'b'], at: 'a');
    final receipt = await queue.playNext(['x']);
    await queue.moved(() async {
      final skip = queue.player.skipNext();
      await queue.player.undoPlayNext(receipt);
      await skip;
    });

    expect(await queue.uuids(), ['a', 'x', 'b']);
    expect(queue.engine.currentUuid, 'x');
    await queue.expectLoadedAsStored();
  });

  test('an entry the engine has moved on to stays, before the player has '
      'heard of it', () async {
    final queue = await RunningQueue.create(['a', 'b', 'x', 'y']);
    await queue.start(['a', 'b'], at: 'a');
    final receipt = await queue.playNext(['x', 'y']);
    queue.engine.commitSilently(receipt.itemIds.first);
    final sound = queue.sound();

    await queue.player.undoPlayNext(receipt);
    expect(await queue.uuids(), ['a', 'x', 'b']);
    expect(queue.engine.currentUuid, 'x');
    expect(queue.sound(), sound);
    await queue.expectLoadedAsStored();
  });
}

void _staleTests() {
  for (final (label, change)
      in <(String, Future<void> Function(RunningQueue, PlayNextReceipt))>[
        ('the added track began to play', (queue, _) => queue.skipNext()),
        (
          'the added track was removed by hand',
          (queue, receipt) =>
              queue.player.removeFromQueue(receipt.itemIds.single),
        ),
        (
          'a new queue with the same track started',
          (queue, _) => queue.start(['b', 'x'], at: 'b'),
        ),
        ('a first Undo', (queue, r) => queue.player.undoPlayNext(r)),
      ]) {
    test('an Undo after $label changes nothing', () async {
      final queue = await RunningQueue.create(['a', 'b', 'x']);
      await queue.start(['a', 'b'], at: 'a');
      final receipt = await queue.playNext(['x']);
      await change(queue, receipt);
      Future<List<int>> own() async => [
        for (final e in await queue.repo.getPlaybackEntries(receipt.sessionId))
          e.itemId,
      ];
      final stored = await queue.stored();
      final before = await own();
      final loaded = queue.engine.loadedItemIds;
      final sound = queue.sound();

      await queue.player.undoPlayNext(receipt);
      expect(await queue.stored(), stored);
      expect(await own(), before);
      expect(queue.engine.loadedItemIds, loaded);
      expect(queue.sound(), sound);
    });
  }
}

void _windowTests() {
  test('entries that are not loaded are taken out too, and so are more than '
      'are ever loaded', () async {
    final queue = await RunningQueue.create([
      'a',
      'b',
      'c',
      'x',
      ...sixtyTracks,
    ]);
    await queue.start(['a', 'b', 'c'], at: 'a');
    final far = await queue.playNext(['x']);
    final many = await queue.playNext(sixtyTracks);
    expect(queue.engine.hasItem(far.itemIds.single), isFalse);

    await queue.player.undoPlayNext(far);
    expect(await queue.uuids(), ['a', ...sixtyTracks, 'b', 'c']);
    await queue.expectLoadedAsStored();

    await queue.player.undoPlayNext(many);
    expect(await queue.uuids(), ['a', 'b', 'c']);
    await queue.expectLoadedAsStored();
    await queue.skipNext();
    expect(queue.engine.currentUuid, 'b');
  });

  test('an Undo of a very long Play next, pressed in the middle of it, takes '
      'out all that is still ahead', () async {
    final queue = await RunningQueue.create(['a', 'b', ...sixtyTracks]);
    await queue.start(['a', 'b'], at: 'a');
    final long = [for (var i = 0; i < 20; i++) ...sixtyTracks];
    final receipt = await queue.playNext(long);
    await queue.moved(() => queue.player.skipToTrack(receipt.itemIds[99]));
    final sound = queue.sound();

    await queue.player.undoPlayNext(receipt);
    expect(await queue.uuids(), ['a', ...long.take(100), 'b']);
    expect(queue.state.queue.currentItemId, receipt.itemIds[99]);
    expect(queue.sound(), sound);
    await queue.expectLoadedAsStored();
  });
}

void _manyStepsTests() {
  for (final shuffle in const [false, true]) {
    test('over many steps with shuffle ${shuffle ? 'on' : 'off'} every Undo '
        'takes out its own upcoming entries and nothing else', () async {
      final main = ['a', 'b', 'c', 'd', 'e', 'f', 'g', 'h'];
      final queue = await RunningQueue.create([...main, ...sixtyTracks]);
      await queue.start(main, at: 'a');
      if (shuffle) await queue.player.toggleShuffle();
      final random = Random(5);
      final receipts = <PlayNextReceipt>[await queue.playNext(sixtyTracks)];

      for (var step = 0; step < 60; step++) {
        final before = await queue.itemIds();
        final current = before.indexOf(queue.state.queue.currentItemId!);
        switch (random.nextInt(6)) {
          case 0 || 1:
            final from = random.nextInt(50);
            receipts.add(
              await queue.playNext(
                sixtyTracks.sublist(from, from + 1 + random.nextInt(4)),
              ),
            );
          case 2:
            if (current + 1 < before.length) await queue.skipNext();
          case 3:
            await queue.addToQueue([main[random.nextInt(main.length)]]);
          default:
            final receipt = receipts[random.nextInt(receipts.length)];
            final sound = queue.sound();
            await queue.player.undoPlayNext(receipt);
            expect(await queue.itemIds(), [
              for (final (i, id) in before.indexed)
                if (i <= current || !receipt.itemIds.contains(id)) id,
            ], reason: 'step $step');
            expect(queue.sound(), sound, reason: 'step $step');
        }
        await queue.expectLoadedAsStored();
      }
    });
  }
}
