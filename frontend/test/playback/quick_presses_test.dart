// Presses of Next, Previous and a row that come faster than they are carried
// out, or while a sync runs.
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/running_queue.dart';

void main() {
  _duringSyncTests();
  _deletedPlayingTests();
  _deletedStretchTests();
  _manyDeletionsTests();
  _countTests();
  _lateReportTests();
}

List<String> _tracks(int count) => [for (var i = 0; i < count; i++) 't$i'];

Future<RunningQueue> _playing(int count, {required String at}) async {
  final queue = await RunningQueue.create(_tracks(count));
  await queue.start(_tracks(count), at: at);
  return queue;
}

/// Expects that [uuid] sounds, is shown and is saved.
Future<void> _expectPlays(RunningQueue queue, String uuid) async {
  await queue.settled();
  expect(queue.engine.currentUuid, uuid);
  expect(queue.shown, (uuid, Duration.zero, true));
  expect(await queue.storedPlace(), (uuid, 0));
}

void _duringSyncTests() {
  test('Next goes to the track behind the playing one after a sync has removed '
      'earlier ones, before the player hears of it', () async {
    final queue = await _playing(14, at: 't10');
    await queue.syncDeletes(['t2', 't3']);
    await queue.player.skipNext();
    await _expectPlays(queue, 't11');
  });

  test('Previous goes to the track before the playing one after a sync has '
      'removed earlier ones', () async {
    final queue = await _playing(14, at: 't10');
    await queue.syncDeletes(['t2', 't3']);
    await queue.player.skipPrevious();
    await _expectPlays(queue, 't9');
  });

  test('with repeat of all, Next at the last track goes to the first one that '
      'is left, and Previous goes back', () async {
    final queue = await _playing(6, at: 't4');
    await queue.player.cycleQueueRepeatMode();
    await queue.syncDeletes(['t0', 't2']);
    await queue.player.skipNext();
    await _expectPlays(queue, 't5');
    await queue.player.skipNext();
    await _expectPlays(queue, 't1');
    await queue.player.skipPrevious();
    await _expectPlays(queue, 't5');
  });
}

void _deletedPlayingTests() {
  for (final (deleted, press, landing) in const [
    (['t2', 't3', 't10'], 'Next', 't11'),
    (['t2', 't3', 't10'], 'Previous', 't9'),
    (['t10'], 'Next', 't11'),
    (['t9', 't10', 't11'], 'Next', 't12'),
    (['t9', 't10', 't11'], 'Previous', 't8'),
  ]) {
    test('$press goes to $landing after a sync has removed $deleted, the '
        'playing t10 with them', () async {
      final queue = await _playing(14, at: 't10');
      final changed = await queue.syncDeletes(deleted);
      await _press(queue, next: press == 'Next');
      await _expectPlays(queue, landing);

      final loads = queue.engine.seedCalls.length;
      await queue.player.reconcileAfterSyncQueueMutation(changed);
      await _expectPlays(queue, landing);
      expect(queue.engine.seedCalls, hasLength(loads));
    });
  }

  test('Next does nothing when the removed track was the last one, and '
      'Previous goes to the one before it', () async {
    final queue = await _playing(6, at: 't5');
    await queue.syncDeletes(['t1', 't5']);
    final sound = queue.sound();
    await queue.player.skipNext();
    expect(queue.sound(), sound);
    await queue.player.skipPrevious();
    await _expectPlays(queue, 't4');
  });

  test('Next goes to the second track when the removed one was the '
      'first', () async {
    final queue = await _playing(6, at: 't0');
    await queue.syncDeletes(['t0']);
    await queue.player.skipNext();
    await _expectPlays(queue, 't1');
  });

  test('Previous counts from the track that sounds when the player has gone on '
      'into a removed one', () async {
    final queue = await _playing(6, at: 't2');
    final next = (await queue.itemIds())[3];
    await queue.syncDeletes(['t3']);
    queue.engine.playOnTo(next);
    await pumpEventQueue();
    await queue.player.skipPrevious();
    await _expectPlays(queue, 't2');
  });
}

Future<void> _press(RunningQueue queue, {required bool next}) =>
    next ? queue.player.skipNext() : queue.player.skipPrevious();

/// Everything that is loaded around the playing track is removed with it.
void _deletedStretchTests() {
  for (final (next, landing) in const [(true, 't75'), (false, 't4')]) {
    test('${next ? 'Next' : 'Previous'} goes past a long removed stretch to '
        '$landing', () async {
      final queue = await _playing(80, at: 't20');
      await queue.syncDeletes(_tracks(75).sublist(5));
      await _press(queue, next: next);
      await _expectPlays(queue, landing);
    });
  }

  for (final repeatsAll in [false, true]) {
    for (final (next, landing) in const [(true, 't79'), (false, 't4')]) {
      test('with repeat ${repeatsAll ? 'of all' : 'off'}, '
          '${next ? 'Next' : 'Previous'} goes to $landing when one track is '
          'left behind a long removed stretch', () async {
        final queue = await _playing(80, at: 't20');
        if (repeatsAll) await queue.player.cycleQueueRepeatMode();
        await queue.syncDeletes(_tracks(79).sublist(5));
        await _press(queue, next: next);
        await _expectPlays(queue, landing);
      });
    }
  }

  for (final (next, landing) in const [(true, null), (false, 't4')]) {
    test('${next ? 'Next' : 'Previous'} goes to ${landing ?? 'nothing'} when '
        'the one track left behind a long removed stretch is removed '
        'too', () async {
      final queue = await _playing(80, at: 't20');
      await queue.syncDeletes(_tracks(79).sublist(5));
      await queue.syncDeletes(['t79']);
      final sound = queue.sound();
      await _press(queue, next: next);
      if (landing == null) return expect(queue.sound(), sound);
      await _expectPlays(queue, landing);
    });
  }

  test('at the end of the queue Next does nothing after a long stretch was '
      'removed, and Previous goes to the track before it', () async {
    final queue = await _playing(20, at: 't19');
    await queue.syncDeletes(_tracks(20).sublist(5));
    final sound = queue.sound();
    await queue.player.skipNext();
    expect(queue.sound(), sound);
    await queue.player.skipPrevious();
    await _expectPlays(queue, 't4');
  });
}

void _manyDeletionsTests() {
  test('over many syncs that remove the playing track, each press goes to the '
      'nearest track left on its side', () async {
    final queue = await _playing(150, at: 't70');
    final random = Random(5);
    for (var step = 0; step < 25; step++) {
      final before = await queue.uuids();
      final at = before.indexOf(queue.shown.$1!);
      final gone = {
        at,
        for (var i = 0; i < 4; i++) max(0, at - 4) + random.nextInt(9),
      };
      final next = random.nextBool();
      var landing = at;
      while (gone.contains(landing)) {
        landing += next ? 1 : -1;
      }

      final changed = await queue.syncDeletes([
        for (final i in gone) before[i],
      ]);
      await _press(queue, next: next);
      await _expectPlays(queue, before[landing]);
      await queue.player.reconcileAfterSyncQueueMutation(changed);
      await _expectPlays(queue, before[landing]);
      await queue.expectLoadedAsStored();
    }
  });
}

void _countTests() {
  test('three presses of Next at once move three tracks', () async {
    final queue = await _playing(6, at: 't0');
    await Future.wait([for (var i = 0; i < 3; i++) queue.player.skipNext()]);
    await _expectPlays(queue, 't3');
  });

  test('Next and Previous at once end where they began; of two presses of '
      'Previous 4 seconds into a track the first goes to its start', () async {
    final queue = await _playing(6, at: 't2');
    await Future.wait([queue.player.skipNext(), queue.player.skipPrevious()]);
    await _expectPlays(queue, 't2');

    await queue.playTo(const Duration(seconds: 4));
    final moves = queue.engine.seekedItems.length;
    await Future.wait([
      queue.player.skipPrevious(),
      queue.player.skipPrevious(),
    ]);
    await _expectPlays(queue, 't1');
    expect(queue.engine.seekedItems, hasLength(moves + 1));
  });
}

void _lateReportTests() {
  test('a track tapped right after Next stays the shown one, and the next Next '
      'counts from it', () async {
    final queue = await _playing(80, at: 't0');
    final tapped = (await queue.itemIds())[75];
    await Future.wait([
      queue.player.skipNext(),
      queue.player.skipToTrack(tapped),
    ]);
    await pumpEventQueue();
    await _expectPlays(queue, 't75');

    await queue.player.skipNext();
    await _expectPlays(queue, 't76');
  });
}
