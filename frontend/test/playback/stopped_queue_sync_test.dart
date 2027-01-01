// A sync that deletes tracks of a queue that was stopped.
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/queue_repeat_mode.dart';
import 'package:frontend/playback/playback_wiring.dart';

import '../helpers/running_queue.dart';

const _place = Duration(seconds: 40);

void main() {
  _standingTests();
  _pressTests();
  _repeatOneTests();
  _longQueueTests();
  _waitingPlaceTests();
  _manyStepsTests();
}

/// The queue [uuids], stopped by the system's controls [_place] into [at].
Future<RunningQueue> _stopped(List<String> uuids, {required String at}) async {
  final queue = await RunningQueue.create([...uuids, ...sixtyTracks]);
  queue.container.listen(playbackWiringProvider, (_, _) {});
  await queue.start(uuids, at: at);
  await queue.playTo(_place);
  await _stop(queue);
  return queue;
}

Future<void> _stop(RunningQueue queue) async {
  await queue.mediaSession.stop();
  await queue.settled();
}

/// Expects that [uuid] is shown stopped at [position], with nothing loaded
/// since [loads].
void _expectStopped(
  RunningQueue queue,
  String uuid,
  Duration position, {
  required int loads,
  String? reason,
}) {
  expect(queue.shown, (uuid, position, false), reason: reason);
  expect(queue.state.playback.isStopped, isTrue, reason: reason);
  expect(queue.engine.seedCalls, hasLength(loads), reason: reason);
  expect(queue.engine.wantsPlaying, isFalse, reason: reason);
  expect(queue.mediaSession.mediaItem.value, isNull, reason: reason);
}

/// Expects that [uuid] sounds since [position], loaded once since [loads].
Future<void> _expectPlays(
  RunningQueue queue,
  String uuid,
  Duration position, {
  required int loads,
}) async {
  await queue.settled();
  expect(queue.shown, (uuid, position, true));
  expect(queue.engine.currentUuid, uuid);
  expect(queue.engine.wantsPlaying, isTrue);
  expect(queue.engine.seedCalls, hasLength(loads + 1));
  expect(queue.engine.seedCalls.last.initialPosition, position);
  await queue.expectLoadedAsStored();
}

void _standingTests() {
  test('nothing is loaded and the media controls stay away; Play goes on at '
      'the kept place, or starts the next track that is left when that one '
      'was deleted', () async {
    final queue = await _stopped(['a', 'b', 'c', 'd'], at: 'b');
    var loads = queue.engine.seedCalls.length;
    await queue.syncedDeletionOf(['c']);
    _expectStopped(queue, 'b', _place, loads: loads);
    await queue.player.resume();
    await _expectPlays(queue, 'b', _place, loads: loads);

    await _stop(queue);
    loads = queue.engine.seedCalls.length;
    await queue.syncedDeletionOf(['b']);
    _expectStopped(queue, 'd', Duration.zero, loads: loads);
    expect(queue.state.queue.totalCount, 2);
    expect(queue.state.queue.currentPlayPosition, 1);
    expect(await queue.storedPlace(), ('d', 0));
    await queue.player.togglePlayPause();
    await _expectPlays(queue, 'd', Duration.zero, loads: loads);
  });

  test('the track before the deleted last one is where Play starts', () async {
    final queue = await _stopped(['a', 'b'], at: 'b');
    final loads = queue.engine.seedCalls.length;
    await queue.syncedDeletionOf(['b']);
    _expectStopped(queue, 'a', Duration.zero, loads: loads);
    await queue.player.resume();
    await _expectPlays(queue, 'a', Duration.zero, loads: loads);
  });
}

void _pressTests() {
  test('Next and Play before the player has heard of the deletion go to the '
      'track behind the deleted one, also when shuffle was switched off after '
      'the stop', () async {
    final queue = await _stopped(['a', 'b', 'c', 'd'], at: 'a');
    await queue.player.toggleShuffle();
    expect(await queue.uuids(), ['a', 'c', 'd', 'b']);
    await queue.player.skipToTrack((await queue.itemIds()).last);
    await _stop(queue);
    await queue.player.toggleShuffle();
    await queue.syncDeletes(['b']);
    await queue.player.skipNext();
    await queue.settled();
    expect(queue.engine.currentUuid, 'c');

    await _stop(queue);
    final loads = queue.engine.seedCalls.length;
    final changed = await queue.syncDeletes(['c']);
    await queue.player.resume();
    await _expectPlays(queue, 'd', Duration.zero, loads: loads);
    await queue.player.reconcileAfterSyncQueueMutation(changed);
    await _expectPlays(queue, 'd', Duration.zero, loads: loads);
  });

  for (final (next, landing) in const [(true, 'd'), (false, 'a')]) {
    test('${next ? 'Next' : 'Previous'} counts from the track that took the '
        'place of the deleted one', () async {
      final queue = await _stopped(['a', 'b', 'c', 'd'], at: 'b');
      final loads = queue.engine.seedCalls.length;
      await queue.syncedDeletionOf(['b']);
      _expectStopped(queue, 'c', Duration.zero, loads: loads);
      await (next ? queue.player.skipNext() : queue.player.skipPrevious());
      await queue.settled();
      expect(queue.shown.$1, landing);
      expect(queue.engine.currentUuid, landing);
      expect(queue.engine.wantsPlaying, isTrue);
      expect(queue.engine.seedCalls, hasLength(loads + 1));
      expect(await queue.storedPlace(), (landing, 0));
    });
  }
}

void _repeatOneTests() {
  test('with Repeat one, Next before the player has heard of the deletion '
      'starts the track in the place of the deleted one', () async {
    final queue = await _stopped(['d', 'c', 'b', 'a'], at: 'c');
    await queue.player.cycleQueueRepeatMode();
    await queue.player.cycleQueueRepeatMode();
    expect(queue.state.queue.repeatMode, QueueRepeatMode.one);
    final loads = queue.engine.seedCalls.length;

    final changed = await queue.syncDeletes(['c']);
    await queue.player.skipNext();
    await queue.settled();
    expect((queue.shown.$1, queue.shown.$2), ('b', Duration.zero));
    expect(queue.engine.currentUuid, 'b');
    expect(queue.engine.wantsPlaying, isTrue);
    expect(queue.engine.seedCalls, hasLength(loads + 1));
    expect(await queue.storedPlace(), ('b', 0));

    await queue.playTo(_place);
    await queue.player.reconcileAfterSyncQueueMutation(changed);
    await queue.settled();
    expect(queue.shown, ('b', _place, true));
    expect(queue.engine.seedCalls, hasLength(loads + 1));
    await queue.expectLoadedAsStored();
  });
}

void _longQueueTests() {
  test('a second sync finds nothing left of what was loaded before the '
      'stop', () async {
    final uuids = [for (var i = 0; i < 200; i++) 't$i'];
    final queue = await _stopped(uuids, at: 't50');
    final issues = queue.collectIssues();
    final loads = queue.engine.seedCalls.length;
    await queue.syncedDeletionOf(uuids.sublist(1, 198));
    await queue.syncedDeletionOf(['t0']);
    _expectStopped(queue, 't198', Duration.zero, loads: loads);
    expect(issues, isEmpty);
    await queue.player.resume();
    await _expectPlays(queue, 't198', Duration.zero, loads: loads);
  });
}

void _waitingPlaceTests() {
  test('a stopped player stays stopped while the saved place waits for '
      'streams', () async {
    final queue = await RunningQueue.create(
      ['a', 'b', 'c'],
      downloaded: ['c'],
      offline: true,
      saved: const SavedPlace(['a', 'b', 'c'], at: 'b', position: _place),
    );
    queue.container.listen(playbackWiringProvider, (_, _) {});
    await _stop(queue);
    final loads = queue.engine.seedCalls.length;
    await queue.syncedDeletionOf(['a']);
    _expectStopped(queue, 'c', Duration.zero, loads: loads);
    expect(await queue.storedPlace(), ('b', 40000));

    await queue.syncedDeletionOf(['c']);
    _expectStopped(queue, 'b', _place, loads: loads);
    expect(await queue.storedPlace(), ('b', 40000));
  });
}

void _manyStepsTests() {
  test('over many deletions and edits a stopped queue loads nothing, and Play '
      'starts the track it shows', () async {
    final uuids = [for (var i = 0; i < 90; i++) 't$i'];
    final queue = await _stopped(uuids, at: 't0');
    final issues = queue.collectIssues();
    final loads = queue.engine.seedCalls.length;
    final held = [...queue.engine.loadedItemIds];
    final random = Random(11);
    var added = 0;

    for (var step = 0; step < 40; step++) {
      final before = await queue.uuids();
      final at = before.indexOf(queue.shown.$1!);
      final reason = 'step $step';
      var stands = before[at];
      switch (random.nextInt(5)) {
        case 0:
          await queue.playNext([sixtyTracks[added++]]);
        case 1:
          await queue.player.toggleShuffle();
        case 2 when at + 1 < before.length:
          await queue.player.removeFromQueue((await queue.itemIds())[at + 1]);
        case 3 when at + 2 < before.length:
          await queue.syncedDeletionOf([before[at], before[at + 1]]);
          stands = before[at + 2];
        default:
          final other = random.nextInt(before.length);
          if (other != at) await queue.syncedDeletionOf([before[other]]);
      }
      await queue.settled();
      final after = await queue.uuids();
      final position = stands == 't0' ? _place : Duration.zero;
      _expectStopped(queue, stands, position, loads: loads, reason: reason);
      expect(
        queue.state.queue.currentPlayPosition,
        after.indexOf(stands),
        reason: reason,
      );
      expect(queue.state.queue.totalCount, after.length, reason: reason);
      expect((await queue.storedPlace()).$1, stands, reason: reason);
    }
    expect(queue.engine.loadedItemIds, held);
    expect(issues, isEmpty);
    expect(queue.failures.errors, isEmpty);
    final stands = queue.shown.$1!;
    expect(stands, isNot('t0'));
    await queue.player.resume();
    await _expectPlays(queue, stands, Duration.zero, loads: loads);
  });
}
