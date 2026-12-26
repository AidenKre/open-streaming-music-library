// The queue of the last run when the app starts without network: it, its track
// and its position are still there once streams can be played again.
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/playback/audio_state.dart';
import 'package:frontend/playback/playback_requests.dart';

import '../helpers/queue_fixtures.dart';
import '../helpers/running_queue.dart';

const _place = Duration(milliseconds: 12345);

void main() {
  _nothingPlayableTests();
  _otherTrackShownTests();
  _pressTests();
  _editTests();
  _nothingLeftToShowTest();
  _additionTests();
  _additionFailureTests();
  _addWhileAnotherIsShownTests();
  _manyChangesOfNetworkTest();
}

/// An offline start with the queue `a b c`, left [_place] into [at].
Future<RunningQueue> _offline({
  required String at,
  List<String> downloaded = const [],
}) => RunningQueue.create(
  ['a', 'b', 'c', 'x', 'y'],
  saved: SavedPlace(const ['a', 'b', 'c'], at: at, position: _place),
  downloaded: downloaded,
  offline: true,
);

void _nothingPlayableTests() {
  test('a queue of which nothing can play offline is restored once, paused at '
      'its place, when streams are back', () async {
    final queue = await _offline(at: 'b');
    expect(queue.engine.seedCalls, isEmpty);

    await queue.goOnline();
    expect(queue.shown, ('b', _place, false));
    expect(queue.engine.seedCalls.single.initialPosition, _place);
    expect(queue.engine.wantsPlaying, isFalse);
    expect(await queue.storedPlace(), ('b', 12345));
    expect(await queue.uuids(), ['a', 'b', 'c']);
  });

  test('a list started before streams are back stays; without one the saved '
      'queue is restored', () async {
    final left = await _offline(at: 'b', downloaded: ['x', 'y']);
    await left.goOnline();
    expect(left.shown, ('b', _place, false));

    final queue = await _offline(at: 'b', downloaded: ['x', 'y']);
    await queue.start(['x', 'y'], at: 'y');
    final loads = queue.engine.seedCalls.length;
    await queue.goOnline();
    expect(queue.shown, ('y', Duration.zero, true));
    expect(queue.engine.seedCalls, hasLength(loads));
    expect(await queue.storedQueues(), ['xy']);
  });

  test('a list that could not start leaves the saved queue to be '
      'restored', () async {
    final queue = await _offline(at: 'b', downloaded: ['x']);
    queue.engine.seedFailuresAfterReplacing = 1;
    final outcome = await queue.request(
      const PlayList(['x'], 0, ListSource('search')),
    );
    expect(outcome, isA<Failed>());
    expect(queue.state.queue.sessionId, isNull);

    await queue.goOnline();
    expect(queue.shown, ('b', _place, false));
    expect(await queue.storedQueues(), ['abc']);
  });
}

void _otherTrackShownTests() {
  test('the saved track comes back when another one was shown and nothing was '
      'pressed', () async {
    final queue = await _offline(at: 'a', downloaded: ['c']);
    expect(queue.shown, ('c', Duration.zero, false));

    // The engine reports where the shown track stands, also while paused.
    queue.engine.emitPosition(const Duration(milliseconds: 7));
    await pumpEventQueue();
    await queue.settled();
    expect(await queue.storedPlace(), ('a', 12345));

    await queue.goOnline();
    expect(queue.shown, ('a', _place, false));
    expect(queue.engine.wantsPlaying, isFalse);
    expect(await queue.storedPlace(), ('a', 12345));
  });

  test('a Stop is no choice of a track: the saved one still comes '
      'back', () async {
    final queue = await _offline(at: 'a', downloaded: ['c']);
    await queue.player.stop();
    expect(await queue.storedPlace(), ('a', 12345));

    await queue.goOnline();
    expect(queue.shown, ('a', _place, false));
  });

  test('after the return the saved place moves with playback again', () async {
    final queue = await _offline(at: 'a', downloaded: ['c']);
    await queue.goOnline();
    await queue.player.seek(const Duration(seconds: 20));
    expect(await queue.storedPlace(), ('a', 20000));
    await queue.skipNext();
    expect(await queue.storedPlace(), ('b', 0));
  });
}

void _pressTests() {
  final presses = <String, Future<void> Function(RunningQueue queue)>{
    'play': (queue) => queue.player.resume(),
    'the play button': (queue) => queue.player.togglePlayPause(),
    'pause': (queue) => queue.player.pause(),
    'seek': (queue) => queue.player.seek(Duration.zero),
    'another track': (queue) async =>
        queue.player.skipToTrack((await queue.itemIds()).last),
    'next': (queue) => queue.player.skipNext(),
    'previous': (queue) => queue.player.skipPrevious(),
  };
  for (final MapEntry(key: name, value: press) in presses.entries) {
    test('the shown track is the new place after a press of $name', () async {
      final queue = await _offline(at: 'a', downloaded: ['c']);
      expect(await queue.storedPlace(), ('a', 12345));
      // The place is given up by the press alone, not by the next save.
      await press(queue);
      await queue.settled();
      expect(await queue.storedPlace(), ('c', 0));

      final loads = queue.engine.seedCalls.length;
      await queue.goOnline();
      expect(queue.state.playback.currentTrack?.uuidId, 'c');
      expect(queue.engine.seedCalls, hasLength(loads));

      final untouched = await _offline(at: 'a', downloaded: ['c']);
      await untouched.goOnline();
      expect(untouched.shown, ('a', _place, false));
    });
  }
}

void _editTests() {
  test('a removal of the saved track gives its place to the shown one; a '
      'removal of another does not', () async {
    final queue = await _offline(at: 'a', downloaded: ['c']);
    final [a, b, _] = await queue.itemIds();
    await queue.player.removeFromQueue(b);
    expect(await queue.storedPlace(), ('a', 12345));

    await queue.player.removeFromQueue(a);
    await queue.settled();
    expect(await queue.storedPlace(), ('c', 0));
    await queue.goOnline();
    expect(queue.shown, ('c', Duration.zero, false));
    expect(await queue.uuids(), ['c']);
  });

  test('a sync that deletes the saved track moves its place on, also while '
      'another one is shown', () async {
    final queue = await _offline(at: 'a', downloaded: ['c']);
    await queue.repo.removeTracksAsSyncDoes(['a']);
    await queue.fixture.remove(['a']);
    await queue.player.reconcileAfterSyncQueueMutation({
      queue.state.queue.sessionId!,
    });
    expect(queue.shown, ('c', Duration.zero, false));
    await queue.goOnline();
    expect(queue.shown, ('b', Duration.zero, false));
  });
}

void _nothingLeftToShowTest() {
  test('a sync that deletes the only track that could be shown leaves none, '
      'and the saved place comes back', () async {
    final queue = await _offline(at: 'a', downloaded: ['c']);
    await queue.repo.removeTracksAsSyncDoes(['c']);
    await queue.fixture.remove(['c']);
    await queue.player.reconcileAfterSyncQueueMutation({
      queue.state.queue.sessionId!,
    });
    expect(queue.shown, (null, Duration.zero, false));
    expect(queue.state.queue.sessionId, isNull);
    await queue.goOnline();
    expect(queue.shown, ('a', _place, false));
    expect(await queue.uuids(), ['a', 'b']);
  });
}

void _addWhileAnotherIsShownTests() {
  // The saved track, the other downloaded one, and the order the add gives.
  for (final (saved, shown, order) in [
    ('c', 'a', ['a', 'b', 'c', 'x']),
    ('a', 'c', ['a', 'x', 'b', 'c']),
  ]) {
    for (final position in EnqueuePosition.values) {
      test('an add at the ${position.name} while $shown is shown for $saved '
          'goes behind the saved track', () async {
        final queue = await _offline(at: saved, downloaded: [shown, 'x']);
        expect(queue.shown, (shown, Duration.zero, false));

        final accepted = await queue.submit(Enqueue(const ['x'], position));

        expect(accepted.addition, isNotNull);
        expect(queue.shown, (shown, Duration.zero, false));
        expect(queue.state.queue.totalCount, 4);
        await queue.expectLoadedAsStored();
        expect(await queue.storedPlace(), (saved, 12345));
        await queue.goOnline();
        expect(queue.shown, (saved, _place, false));
        expect(await queue.uuids(), order);
      });
    }
  }
}

void _additionTests() {
  for (final (position, order) in [
    (EnqueuePosition.next, ['a', 'b', 'x', 'c']),
    (EnqueuePosition.end, ['a', 'b', 'x', 'c']),
  ]) {
    test('an add at the ${position.name} goes to the saved queue that is not '
        'restored yet, and nothing plays', () async {
      final queue = await _offline(at: 'b', downloaded: ['x']);
      final accepted = await queue.submit(Enqueue(const ['x'], position));

      expect(accepted.addition, isNull, reason: 'it is the shown track');
      expect(await queue.storedQueues(), [order.join()]);
      expect(queue.shown, ('x', Duration.zero, false));
      expect(queue.engine.wantsPlaying, isFalse);
      expect(queue.engine.playCalls, 0);
      expect(await queue.storedPlace(), ('b', 12345));

      await queue.goOnline();
      expect(queue.shown, ('b', _place, false));
      expect(await queue.uuids(), order);
    });
  }

  test('a second add goes behind the first in the same queue', () async {
    final queue = await _offline(at: 'c', downloaded: ['x', 'y']);
    await Future.wait([
      queue.submit(const Enqueue(['x'], EnqueuePosition.end)),
      queue.submit(const Enqueue(['y'], EnqueuePosition.end)),
    ]);
    expect(await queue.storedQueues(), ['abcxy']);
    expect(queue.shown, ('x', Duration.zero, false));
  });

  test('a track that cannot play offline is refused and the saved queue stays '
      'as it was, to be restored', () async {
    final queue = await _offline(at: 'b');
    final outcome = await queue.request(
      const Enqueue(['x'], EnqueuePosition.end),
    );
    expect(outcome, isA<RejectedUnplayableOffline>());
    expect(await queue.storedQueues(), ['abc']);
    await queue.goOnline();
    expect(queue.shown, ('b', _place, false));
  });
}

void _additionFailureTests() {
  test('an add that cannot be stored leaves the saved queue as it '
      'was', () async {
    final queue = await _offline(at: 'b', downloaded: ['x']);
    queue.failNextOrderWrite();
    final outcome = await queue.request(
      const Enqueue(['x'], EnqueuePosition.end),
    );
    expect(outcome, isA<Failed>());
    expect(await queue.storedQueues(), ['abc']);
    await queue.goOnline();
    expect(queue.shown, ('b', _place, false));
  });

  test('an add that was stored is not an error when the queue cannot be shown '
      'then', () async {
    final queue = await _offline(at: 'b', downloaded: ['x']);
    queue.engine.seedFailuresAfterReplacing = 1;
    await queue.submit(const Enqueue(['x'], EnqueuePosition.end));
    expect(await queue.storedQueues(), ['abxc']);
    await queue.goOnline();
    expect(queue.shown, ('b', _place, false));
  });
}

void _manyChangesOfNetworkTest() {
  test('over many losses of the network before the first press, the saved '
      'place is never lost', () async {
    final queue = await _offline(at: 'a', downloaded: ['c']);
    final random = Random(7);
    var online = false;
    for (var step = 0; step < 40; step++) {
      switch (random.nextInt(5)) {
        case 0:
          await queue.goOnline();
          online = true;
        case 1:
          queue.goOffline();
        case 2:
          await queue.player.stop();
        case 3:
          await queue.player.toggleShuffle();
        default:
          queue.engine.emitPosition(queue.engine.position);
          await pumpEventQueue();
      }
      await queue.settled();
      final reason = 'step $step';
      expect(await queue.storedPlace(), ('a', 12345), reason: reason);
      expect(queue.shown, (
        online ? 'a' : 'c',
        online ? _place : Duration.zero,
        false,
      ), reason: reason);
      expect(queue.state.playback.status, isNot(PlayerStatus.playing));
    }
    expect(online, isTrue);
  });
}
