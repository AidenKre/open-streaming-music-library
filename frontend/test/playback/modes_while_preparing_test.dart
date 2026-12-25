// Repeat and shuffle pressed while a new list is being prepared.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/queue_repeat_mode.dart';
import 'package:frontend/playback/playback_requests.dart';

import '../helpers/running_queue.dart';

const _list = PlayList(['a', 'b', 'c', 'd', 'e'], 1, ListSource('search'));

void main() {
  _heldTracksTest();
  _writtenListTests();
  _ownOrderTests();
}

Future<RunningQueue> _playingX() async {
  final queue = await RunningQueue.create(['a', 'b', 'c', 'd', 'e', 'x']);
  await queue.start(['x'], at: 'x');
  return queue;
}

/// Expects the queue [order], shown and stored with these modes.
Future<void> _expectQueue(
  RunningQueue queue,
  List<String> order, {
  required String playing,
  required QueueRepeatMode repeat,
  required bool shuffle,
}) async {
  expect(await queue.uuids(), order);
  expect(queue.shown, (playing, Duration.zero, true));
  expect(queue.state.queue.currentPlayPosition, order.indexOf(playing));
  expect(queue.state.queue.repeatMode, repeat);
  expect(queue.state.shuffle.shuffleOn, shuffle);
  final stored = await queue.repo.getActiveSession();
  expect(stored?.repeatMode, repeat.name);
  expect(stored?.shuffleEnabled, shuffle);
  await queue.expectLoadedAsStored();
}

void _heldTracksTest() {
  test('pressed while the tracks are read, both hold for the list', () async {
    final queue = await _playingX();
    final tracks = Completer<ReplaceQueue>();
    final started = queue.submit(PlayOnceRead(() => tracks.future));
    await queue.player.cycleQueueRepeatMode();
    await queue.player.toggleShuffle();
    tracks.complete(_list);
    await started;
    await _expectQueue(
      queue,
      ['a', 'b', 'd', 'e', 'c'],
      playing: 'b',
      repeat: QueueRepeatMode.all,
      shuffle: true,
    );
  });
}

void _writtenListTests() {
  test('pressed when the list is written already, both still hold', () async {
    final queue = await _playingX();
    queue.pressAsNextQueueIsWritten(() {
      unawaited(queue.player.cycleQueueRepeatMode());
      unawaited(queue.player.toggleShuffle());
    });
    await queue.submit(_list);
    await _expectQueue(
      queue,
      ['a', 'b', 'd', 'e', 'c'],
      playing: 'b',
      repeat: QueueRepeatMode.all,
      shuffle: true,
    );
  });

  test('shuffle switched off when the list is written already puts it in its '
      'own order', () async {
    final queue = await _playingX();
    await queue.player.toggleShuffle();
    queue.pressAsNextQueueIsWritten(
      () => unawaited(queue.player.toggleShuffle()),
    );
    await queue.submit(_list);
    await _expectQueue(
      queue,
      ['a', 'b', 'c', 'd', 'e'],
      playing: 'b',
      repeat: QueueRepeatMode.off,
      shuffle: false,
    );
  });
}

void _ownOrderTests() {
  const album = AlbumScope(artistId: 1, albumId: 1);
  // The lowest draws put a first and turn b c d into c d b.
  for (final (shuffle, order) in const [
    (ShuffleStart.canonical, ['a', 'b', 'c', 'd']),
    (ShuffleStart.random, ['a', 'c', 'd', 'b']),
  ]) {
    test('a list started with its own order (${shuffle.name}) keeps it, and '
        'takes the repeat mode', () async {
      final queue = await _playingX();
      final own = shuffle == ShuffleStart.random;
      if (own) await queue.player.toggleShuffle();
      queue.pressAsNextQueueIsWritten(() {
        unawaited(queue.player.toggleShuffle());
        unawaited(queue.player.cycleQueueRepeatMode());
      });
      await queue.submit(
        PlayCollection(album, const ['a', 'b', 'c', 'd'], shuffle: shuffle),
      );
      await _expectQueue(
        queue,
        order,
        playing: 'a',
        repeat: QueueRepeatMode.all,
        shuffle: own,
      );
    });
  }
}
