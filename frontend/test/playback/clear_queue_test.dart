import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/playback/playback_engine.dart';
import 'package:frontend/playback/playback_issue_bus.dart';
import 'package:frontend/playback/playback_requests.dart';

import '../helpers/running_queue.dart';

/// Tracks `f0` to `f59`: more than the engine is ever given ahead of the
/// playing one.
final _sixty = [for (var i = 0; i < 60; i++) 'f$i'];

void main() {
  _clearTests();
  _nothingToClearTests();
  _movedOnTests();
  _failureTests();
  _restoreTests();
  _endedTests();
  _staleTests();
  _windowTests();
  _manyStepsTests();
}

/// The queue c a b d e that plays `c`, then the tracks added by hand: `z`,
/// which plays now, and `y x y` behind it. With [shuffle] the source goes on
/// with a b e d: shuffled while `b` played, so that shuffling it again behind
/// `c` would give another order.
Future<RunningQueue> _playingAnAddedTrack({required bool shuffle}) async {
  final queue = await RunningQueue.create([
    ...['a', 'b', 'c', 'd', 'e', 'x', 'y', 'z'],
  ]);
  await queue.start(['c', 'a', 'b', 'd', 'e'], at: shuffle ? 'b' : 'c');
  if (shuffle) {
    await queue.player.toggleShuffle();
    final first = (await queue.itemIds()).first;
    await queue.moved(() => queue.player.skipToTrack(first));
  }
  await queue.addToQueue(['z', 'y', 'x', 'y']);
  await queue.skipNext();
  return queue;
}

Future<ClearedQueue> _clear(RunningQueue queue) async {
  final cleared = await queue.player.clearManual();
  await queue.settled();
  return cleared!;
}

Future<void> _restore(RunningQueue queue, ClearedQueue cleared) async {
  await queue.player.restoreCleared(cleared);
  await queue.settled();
}

/// Runs [command] and expects that it writes nothing and leaves the engine and
/// the state alone. One that [rollsBack] has written rows, though none stays.
Future<void> _expectNoChange(
  RunningQueue queue,
  Future<void> Function() command, {
  bool rollsBack = false,
}) async {
  final written = await queue.rowsWritten();
  final loaded = queue.engine.loadedItemIds;
  final edits = queue.engine.playlistRevision;
  final sound = queue.sound();
  final state = queue.state;
  await command();
  await queue.settled();
  if (!rollsBack) expect(await queue.rowsWritten(), written);
  expect(queue.engine.loadedItemIds, loaded);
  expect(queue.engine.playlistRevision, edits);
  expect(queue.sound(), sound);
  expect(queue.state, same(state));
}

void _clearTests() {
  for (final (shuffle, source) in const [
    (false, ['a', 'b', 'd', 'e']),
    (true, ['a', 'b', 'e', 'd']),
  ]) {
    test('with shuffle ${shuffle ? 'on' : 'off'} Clear takes out what was '
        'added by hand and is still to come, and Undo gives it back', () async {
      final queue = await _playingAnAddedTrack(shuffle: shuffle);
      expect(await queue.uuids(), ['c', 'z', 'y', 'x', 'y', ...source]);
      final before = await queue.itemIds();
      final shown = queue.state.queue;
      final sound = queue.sound();

      final cleared = await _clear(queue);
      expect(
        cleared,
        ClearedQueue(
          sessionId: shown.sessionId!,
          entries: [
            (itemId: before[2], uuid: 'y'),
            (itemId: before[3], uuid: 'x'),
            (itemId: before[4], uuid: 'y'),
          ],
        ),
      );
      expect(await queue.itemIds(), [...before.take(2), ...before.skip(5)]);
      await queue.expectLoadedAsStored();
      expect(queue.engine.loadedItemIds, await queue.itemIds());
      final after = queue.state.queue;
      expect(after.currentItemId, shown.currentItemId);
      expect((after.currentPlayPosition, after.totalCount), (1, 6));
      expect(after.queueVersion, greaterThan(shown.queueVersion));

      await _restore(queue, cleared);
      expect(await queue.uuids(), ['c', 'z', 'y', 'x', 'y', ...source]);
      final restored = await queue.itemIds();
      expect(restored.take(2), before.take(2));
      expect(restored.skip(5), before.skip(5));
      await queue.expectLoadedAsStored();
      expect(queue.engine.loadedItemIds, restored);
      final last = queue.state.queue;
      expect((last.currentPlayPosition, last.totalCount), (1, 9));
      expect(last.queueVersion, greaterThan(after.queueVersion));
      expect(queue.sound(), sound);

      expect(
        (await _clear(queue)).entries.map((entry) => entry.uuid),
        ['y', 'x', 'y'],
        reason: 'what Undo gave back counts as added by hand',
      );
    });
  }
}

void _nothingToClearTests() {
  test('Clear with nothing added by hand still to come answers null and '
      'writes nothing', () async {
    final queue = await RunningQueue.create(['a', 'b', 'c', 'x', 'y']);
    Future<void> clearsNothing() => _expectNoChange(
      queue,
      () async => expect(await queue.player.clearManual(), isNull),
    );
    await clearsNothing();

    await queue.start(['a', 'b', 'c'], at: 'a');
    await clearsNothing();

    await queue.addToQueue(['x', 'y']);
    await queue.skipNext();
    await queue.skipNext();
    expect(queue.engine.currentUuid, 'y');
    await clearsNothing();
  });
}

void _movedOnTests() {
  test('an added track that begins to play while Clear waits for the store '
      'stays', () async {
    final queue = await RunningQueue.create(['a', 'b', 'x', 'y']);
    await queue.start(['a', 'b'], at: 'a');
    await queue.addToQueue(['x', 'y']);
    queue.moveOnAsNextWriteBegins((await queue.itemIds())[1]);

    final cleared = await _clear(queue);
    expect(cleared.entries.single.uuid, 'y');
    expect(await queue.uuids(), ['a', 'x', 'b']);
    expect(queue.engine.currentUuid, 'x');
    await queue.expectLoadedAsStored();
  });

  test('Undo puts the tracks behind a track that begins to play while it '
      'waits for the store', () async {
    final queue = await RunningQueue.create(['a', 'b', 'c', 'x']);
    await queue.start(['a', 'b', 'c'], at: 'a');
    await queue.addToQueue(['x']);
    final cleared = await _clear(queue);
    queue.moveOnAsNextWriteBegins((await queue.itemIds())[1]);

    await _restore(queue, cleared);
    expect(await queue.uuids(), ['a', 'b', 'x', 'c']);
    expect(queue.engine.currentUuid, 'b');
    await queue.expectLoadedAsStored();
  });

  test('a track added while the next one begins to play goes behind '
      'that one', () async {
    final queue = await RunningQueue.create(['a', 'b', 'c', 'x']);
    await queue.start(['a', 'b', 'c'], at: 'a');
    queue.moveOnAsNextWriteBegins((await queue.itemIds())[1]);

    await queue.addToQueue(['x']);
    expect(await queue.uuids(), ['a', 'b', 'x', 'c']);
    expect(queue.engine.currentUuid, 'b');
    await queue.expectLoadedAsStored();
  });
}

void _failureTests() {
  test('a Clear that cannot be stored changes nothing, and a second try '
      'clears', () async {
    final queue = await _playingAnAddedTrack(shuffle: false);
    final stored = await queue.stored();
    await queue.refuseRemovalOf((await queue.itemIds())[3]);

    await _expectNoChange(queue, () async {
      await expectLater(
        queue.player.clearManual(),
        throwsA(predicate((error) => '$error'.contains('refused'))),
      );
      expect(await queue.stored(), stored);
    }, rollsBack: true);

    await queue.allowRemovals();
    expect((await _clear(queue)).entries, hasLength(3));
  });

  test('an Undo that cannot be stored changes nothing, and a second try '
      'gives the tracks back', () async {
    final queue = await _playingAnAddedTrack(shuffle: false);
    final cleared = await _clear(queue);
    final stored = await queue.stored();
    queue.failNextOrderWrite();

    await _expectNoChange(queue, () async {
      await expectLater(
        queue.player.restoreCleared(cleared),
        throwsA(isA<StateError>()),
      );
      expect(await queue.stored(), stored);
    }, rollsBack: true);

    await _restore(queue, cleared);
    expect(await queue.uuids(), [
      ...['c', 'z', 'y', 'x', 'y', 'a', 'b', 'd', 'e'],
    ]);
  });

  test('a Clear and an Undo that were stored hold when a read after them '
      'fails', () async {
    final queue = await _playingAnAddedTrack(shuffle: false);
    final issues = <PlaybackIssue>[];
    final heard = queue.container
        .read(playbackIssueBusProvider)
        .issues
        .listen(issues.add);
    addTearDown(heard.cancel);

    queue.failMetadataReadAfterRemoval();
    final cleared = await _clear(queue);
    expect(cleared.entries, hasLength(3));
    expect(await queue.uuids(), ['c', 'z', 'a', 'b', 'd', 'e']);

    queue.failMetadataReadAfterAdd();
    await _restore(queue, cleared);
    await _restore(queue, cleared);
    expect(await queue.uuids(), [
      ...['c', 'z', 'y', 'x', 'y', 'a', 'b', 'd', 'e'],
    ]);
    expect(issues, [isA<PlaybackTaskFailed>(), isA<PlaybackTaskFailed>()]);
  });
}

void _restoreTests() {
  test('tracks added by hand after Clear stay before those that Undo gives '
      'back', () async {
    final queue = await RunningQueue.create(['a', 'b', 'v', 'w', 'x', 'y']);
    await queue.start(['a', 'b'], at: 'a');
    await queue.addToQueue(['y', 'x']);
    final cleared = await _clear(queue);
    await queue.addToQueue(['w']);
    await queue.playNext(['v']);

    await _restore(queue, cleared);
    expect(await queue.uuids(), ['a', 'v', 'w', 'y', 'x', 'b']);
    await queue.expectLoadedAsStored();
  });

  test('Undo leaves out a track that has left the library', () async {
    final queue = await RunningQueue.create(['a', 'b', 'x', 'y', 'z']);
    await queue.start(['a', 'b'], at: 'a');
    await queue.addToQueue(['y', 'x', 'y', 'z']);
    final cleared = await _clear(queue);
    await queue.fixture.remove(['y']);

    await _restore(queue, cleared);
    expect(await queue.uuids(), ['a', 'x', 'z', 'b']);
    expect(queue.state.queue.totalCount, 4);
    await queue.expectLoadedAsStored();
  });

  test('Undo changes nothing when every track has left the library', () async {
    final queue = await RunningQueue.create(['a', 'b', 'x']);
    await queue.start(['a', 'b'], at: 'a');
    await queue.addToQueue(['x']);
    final cleared = await _clear(queue);
    await queue.fixture.remove(['x']);

    await _expectNoChange(queue, () => queue.player.restoreCleared(cleared));
  });

  test('each of two Clears of the same track has its own Undo', () async {
    final queue = await RunningQueue.create(['a', 'b', 'x']);
    await queue.start(['a', 'b'], at: 'a');
    await queue.addToQueue(['x']);
    final first = await _clear(queue);
    await _restore(queue, first);
    final second = await _clear(queue);

    await _restore(queue, first);
    expect(await queue.uuids(), ['a', 'b']);
    await _restore(queue, second);
    expect(await queue.uuids(), ['a', 'x', 'b']);
  });
}

void _endedTests() {
  test('Undo after the queue has played to its end gives the tracks back and '
      'starts nothing', () async {
    final queue = await RunningQueue.create(['a', 'x', 'y']);
    await queue.start(['a'], at: 'a');
    await queue.addToQueue(['y', 'x']);
    final cleared = await _clear(queue);
    await queue.playToTheEnd();
    final sound = queue.sound();

    await _restore(queue, cleared);
    expect(await queue.uuids(), ['a', 'y', 'x']);
    expect(queue.sound(), sound);
    final playback = queue.state.playback;
    expect(playback.currentTrack?.uuidId, 'a');
    expect(playback.playWhenReady, isFalse);
    expect(playback.processing, EngineProcessingState.completed);
    await queue.expectLoadedAsStored();

    await queue.skipNext();
    expect(queue.engine.currentUuid, 'y');
  });
}

void _staleTests() {
  for (final (label, change)
      in <(String, Future<void> Function(RunningQueue, ClearedQueue))>[
        (
          'another queue of the same tracks was started',
          (queue, _) => queue.start(['a', 'b'], at: 'a'),
        ),
        ('a stop', (queue, _) => queue.player.stop()),
        ('a first Undo', _restore),
        (
          'a first Undo whose tracks were removed again',
          (queue, cleared) async {
            await _restore(queue, cleared);
            await queue.player.removeFromQueue((await queue.itemIds())[1]);
          },
        ),
      ]) {
    test('Undo after $label changes nothing', () async {
      final queue = await RunningQueue.create(['a', 'b', 'x']);
      await queue.start(['a', 'b'], at: 'a');
      await queue.addToQueue(['x']);
      final cleared = await _clear(queue);
      await change(queue, cleared);
      await queue.settled();

      await _expectNoChange(queue, () => queue.player.restoreCleared(cleared));
    });
  }

  test('an Undo pressed twice at once gives the tracks back once', () async {
    final queue = await RunningQueue.create(['a', 'b', 'x']);
    await queue.start(['a', 'b'], at: 'a');
    await queue.addToQueue(['x']);
    final cleared = await _clear(queue);

    await Future.wait([_restore(queue, cleared), _restore(queue, cleared)]);
    expect(await queue.uuids(), ['a', 'x', 'b']);
  });
}

void _windowTests() {
  test('Clear and Undo reach tracks that are not loaded', () async {
    final queue = await RunningQueue.create(['a', 'b', 'c', ..._sixty]);
    await queue.start(['a', 'b', 'c'], at: 'a');
    await queue.addToQueue(_sixty);
    expect(queue.engine.hasItem((await queue.itemIds())[60]), isFalse);

    final cleared = await _clear(queue);
    expect(cleared.entries.map((entry) => entry.uuid), _sixty);
    expect(await queue.uuids(), ['a', 'b', 'c']);
    expect(queue.engine.loadedItemIds, await queue.itemIds());

    await _restore(queue, cleared);
    expect(await queue.uuids(), ['a', ..._sixty, 'b', 'c']);
    await queue.expectLoadedAsStored();
  });
}

void _manyStepsTests() {
  for (final shuffle in const [false, true]) {
    test('over many steps with shuffle ${shuffle ? 'on' : 'off'} Clear and '
        'Undo move only tracks added by hand that are still to come', () async {
      final main = ['a', 'b', 'c', 'd', 'e', 'f', 'g', 'h', 'i', 'j'];
      final queue = await RunningQueue.create([...main, ..._sixty]);
      await queue.start(main, at: 'a');
      if (shuffle) await queue.player.toggleShuffle();
      final random = Random(5);
      final source = (await queue.uuids()).skip(1).toList();
      final played = ['a'];
      var added = <String>[];
      final clears = <ClearedQueue>[];

      for (var step = 0; step < 80; step++) {
        final sound = queue.sound();
        switch (random.nextInt(5)) {
          case 0 || 1:
            final from = random.nextInt(50);
            final uuids = _sixty.sublist(from, from + 1 + random.nextInt(9));
            await queue.addToQueue(uuids);
            added = [...added, ...uuids];
          case 2:
            if (added.isEmpty && source.isEmpty) continue;
            await queue.skipNext();
            played.add((added.isEmpty ? source : added).removeAt(0));
          case 3:
            final cleared = await queue.player.clearManual();
            expect([...?cleared?.entries.map((entry) => entry.uuid)], added);
            if (cleared != null) clears.add(cleared);
            added = [];
            expect(queue.sound(), sound, reason: 'step $step');
          default:
            if (clears.isEmpty) continue;
            final cleared = clears.removeAt(random.nextInt(clears.length));
            await _restore(queue, cleared);
            added = [...added, for (final e in cleared.entries) e.uuid];
            expect(queue.sound(), sound, reason: 'step $step');
        }
        expect(await queue.uuids(), [
          ...played,
          ...added,
          ...source,
        ], reason: 'step $step');
        await queue.expectLoadedAsStored();
      }
    });
  }
}
