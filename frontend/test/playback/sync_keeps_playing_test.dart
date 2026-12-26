// A sync that deletes tracks of the queue that plays.
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/playback/now_playing_publisher.dart';
import 'package:frontend/playback/playback_engine.dart';

import '../helpers/running_queue.dart';

const _place = Duration(seconds: 30);

void main() {
  _otherTrackTests();
  _playingTrackTests();
  _playedOnTests();
  _engineTests();
  _readAheadTests();
  _manyStepsTests();
}

/// The queue [uuids], playing [_place] into [at].
Future<RunningQueue> _playing(List<String> uuids, {required String at}) async {
  final queue = await RunningQueue.create([...uuids, 'x', 'y']);
  await queue.start(uuids, at: at);
  await queue.playTo(_place);
  return queue;
}

void _otherTrackTests() {
  for (final (deleted, playing, left, position) in const [
    ('c', 'a', ['a', 'b'], 0),
    ('a', 'c', ['b', 'c'], 1),
  ]) {
    test(
      'a sync that deletes $deleted leaves $playing playing and loads nothing '
      'again',
      () async {
        final queue = await _playing(['a', 'b', 'c'], at: playing);
        final entries = await queue.entries();
        final gone = entries.singleWhere((e) => e.uuidId == deleted).itemId;
        final sound = queue.sound();

        await queue.syncedDeletionOf([deleted]);
        expect(queue.sound(), sound);
        expect(queue.engine.removedItems, [gone]);
        expect(queue.engine.replacedFutureBatches, isEmpty);
        expect(queue.shown, (playing, _place, true));
        expect(queue.state.queue.totalCount, 2);
        expect(queue.state.queue.currentPlayPosition, position);
        expect(await queue.uuids(), left);
        expect(await queue.storedPlace(), (playing, 30000));
        await queue.expectLoadedAsStored();
      },
    );
  }

  test('a sync that deletes tracks leaves a stopped queue unloaded and at its '
      'place', () async {
    final queue = await _playing(['a', 'b', 'c'], at: 'b');
    queue.container.listen(nowPlayingPublisherProvider, (_, _) {});
    await queue.player.stop();
    final loads = queue.engine.seedCalls.length;

    await queue.syncedDeletionOf(['a']);
    expect(queue.engine.seedCalls, hasLength(loads));
    expect(queue.mediaSession.mediaItem.value, isNull);
    await queue.player.resume();
    expect(queue.shown, ('b', _place, true));
    expect(queue.engine.seedCalls.last.initialPosition, _place);
    await queue.expectLoadedAsStored();
  });
}

void _playingTrackTests() {
  test('only the deletion of the playing track loads: the next one, from its '
      'beginning', () async {
    final queue = await _playing(['a', 'b', 'c', 'd'], at: 'a');
    final loads = queue.engine.seedCalls.length;
    await queue.syncedDeletionOf(['d']);
    expect(queue.engine.seedCalls, hasLength(loads));

    await queue.syncedDeletionOf(['a']);
    expect(queue.engine.seedCalls, hasLength(loads + 1));
    expect(queue.engine.seedCalls.last.initialPosition, Duration.zero);
    expect(queue.engine.currentUuid, 'b');
    expect(queue.engine.wantsPlaying, isTrue);
    expect(queue.shown, ('b', Duration.zero, true));
  });

  test('a track that has just begun plays on when a sync deletes the one '
      'before it', () async {
    final queue = await _playing(['a', 'b', 'c'], at: 'a');
    final loads = queue.engine.seedCalls.length;
    queue.engine.commitSilently((await queue.itemIds())[1]);

    await queue.syncedDeletionOf(['a']);
    expect(queue.engine.seedCalls, hasLength(loads));
    expect(queue.shown, ('b', Duration.zero, true));
    expect(await queue.storedPlace(), ('b', 0));
    await queue.expectLoadedAsStored();
  });
}

/// a plays and a sync deletes [deleted]; the player goes on into b, which it
/// still holds, and is [_place] into it when the sync ends.
Future<RunningQueue> _playedOnInto(
  List<String> uuids, {
  required List<String> deleted,
  bool paused = false,
  bool interrupted = false,
}) async {
  final queue = await RunningQueue.create(uuids);
  await queue.start(uuids, at: 'a');
  final b = (await queue.itemIds())[uuids.indexOf('b')];
  final changed = await queue.syncDeletes(deleted);
  queue.engine.playOnTo(b);
  await pumpEventQueue();
  await queue.playTo(_place);
  if (paused) await queue.player.pause();
  if (interrupted) queue.player.onInterruptionBegan();
  await queue.settled();
  await queue.player.reconcileAfterSyncQueueMutation(changed);
  await queue.settled();
  return queue;
}

void _playedOnTests() {
  for (final paused in [false, true]) {
    test('a player that has gone on into a deleted track and is '
        '${paused ? 'paused' : 'playing'} there goes to the start of the one '
        'after it', () async {
      final queue = await _playedOnInto(
        ['z', 'a', 'b', 'c', 'd'],
        deleted: ['z', 'b'],
        paused: paused,
      );
      expect(queue.engine.currentUuid, 'c');
      expect(queue.engine.seedCalls.last.initialPosition, Duration.zero);
      expect(queue.engine.wantsPlaying, !paused);
      expect(queue.shown, ('c', Duration.zero, !paused));
      expect(await queue.storedPlace(), ('c', 0));
      await queue.expectLoadedAsStored();
    });
  }

  test('a player that has gone on into a long deleted stretch plays the one '
      'track left behind it', () async {
    final uuids = ['a', 'b', for (var i = 0; i < 80; i++) 't$i', 'z'];
    final queue = await _playedOnInto(
      uuids,
      deleted: uuids.sublist(0, uuids.length - 1),
    );
    expect(queue.engine.currentUuid, 'z');
    expect(queue.engine.wantsPlaying, isTrue);
    expect(queue.shown, ('z', Duration.zero, true));
  });

  test('a player that has gone on into the deleted last track rests at the '
      'start of the one before it', () async {
    final queue = await _playedOnInto(['a', 'b'], deleted: ['b']);
    expect(queue.engine.currentUuid, 'a');
    expect(queue.engine.wantsPlaying, isFalse);
    expect(queue.shown, ('a', Duration.zero, false));
    expect(await queue.storedPlace(), ('a', 0));
  });

  test('the end of an interruption that began in the deleted last track starts '
      'nothing', () async {
    final queue = await _playedOnInto(
      ['a', 'b'],
      deleted: ['b'],
      interrupted: true,
    );
    queue.player.onInterruptionEnded(shouldResume: true);
    await queue.settled();
    expect(queue.engine.wantsPlaying, isFalse);
    expect(queue.shown, ('a', Duration.zero, false));
  });
}

void _engineTests() {
  test('a player that has failed for good is set up again, where the track '
      'stood; a sound one is not', () async {
    final queue = await _playing(['a', 'b', 'c', 'd'], at: 'b');
    var loads = queue.engine.seedCalls.length;
    await queue.syncedDeletionOf(['d']);
    expect(queue.engine.seedCalls, hasLength(loads));

    for (var failure = 0; failure < 4; failure++) {
      queue.engine.emitCommandFailure(
        EngineCommandFailure(
          runtimeId: queue.engine.runtimeId,
          seedRevision: queue.engine.seedRevision,
          playlistRevision: queue.engine.playlistRevision,
          command: EngineCommand.insert,
          reason: EngineCommandFailureReason.failed,
          diverged: true,
        ),
      );
      await pumpEventQueue();
      await queue.settled();
    }
    loads = queue.engine.seedCalls.length;
    await queue.syncedDeletionOf(['a']);
    expect(queue.engine.seedCalls, hasLength(loads + 1));
    expect(queue.engine.seedCalls.last.initialPosition, _place);
    expect(
      queue.engine.seedCalls.last.cause,
      PlaybackTransitionCause.reconcileContinuation,
    );
    expect(queue.engine.currentUuid, 'b');
  });
}

void _readAheadTests() {
  test('tracks that were left out while the sync ran are loaded in their '
      'place', () async {
    final uuids = [for (var i = 0; i < 120; i++) 't$i'];
    final queue = await _playing(uuids, at: 't0');
    final loads = queue.engine.seedCalls.length;
    final changed = await queue.syncDeletes(['t1', 't2', 't3']);
    final next = (await queue.entries()).singleWhere((e) => e.uuidId == 't45');
    await queue.moved(() async => queue.engine.playOnTo(next.itemId));
    await pumpEventQueue();
    await queue.settled();
    expect(queue.engine.addedBatches, isNotEmpty, reason: 'read ahead');

    await queue.player.reconcileAfterSyncQueueMutation(changed);
    await queue.settled();
    expect(queue.engine.seedCalls, hasLength(loads));
    expect(queue.engine.currentUuid, 't45');
    await queue.expectLoadedAsStored();
  });
}

void _manyStepsTests() {
  test('over many deletions, moves and added tracks the track that sounds is '
      'shown and saved, and is loaded again only when it was '
      'deleted', () async {
    final uuids = [for (var i = 0; i < 90; i++) 't$i'];
    final queue = await RunningQueue.create([...uuids, ...sixtyTracks]);
    await queue.start(uuids, at: 't0');
    final random = Random(7);
    var added = 0;

    for (var step = 0; step < 40; step++) {
      final before = await queue.uuids();
      final at = before.indexOf(queue.engine.currentUuid!);
      final loads = queue.engine.seedCalls.length;
      final reason = 'step $step';
      switch (random.nextInt(5)) {
        case 0 when at + 1 < before.length:
          await queue.moved(queue.player.skipNext);
          expect(queue.engine.currentUuid, before[at + 1], reason: reason);
        case 1:
          await queue.playNext([sixtyTracks[added++]]);
        case 2 when at + 1 < before.length:
          await queue.syncedDeletionOf([before[at]]);
          expect(queue.engine.currentUuid, before[at + 1], reason: reason);
          expect(queue.engine.seedCalls, hasLength(loads + 1), reason: reason);
        default:
          final near = max(0, at - 3) + random.nextInt(7);
          final gone = {near, random.nextInt(before.length)}
            ..removeWhere((i) => i == at || i >= before.length);
          await queue.syncedDeletionOf([for (final i in gone) before[i]]);
          expect(queue.engine.currentUuid, before[at], reason: reason);
          expect(queue.engine.seedCalls, hasLength(loads), reason: reason);
      }
      await queue.settled();
      expect(queue.shown.$1, queue.engine.currentUuid, reason: reason);
      final stored = await queue.uuids();
      expect((await queue.storedPlace()).$1, queue.shown.$1, reason: reason);
      expect(queue.state.queue.totalCount, stored.length, reason: reason);
      expect(
        queue.state.queue.currentPlayPosition,
        stored.indexOf(queue.shown.$1!),
        reason: reason,
      );
      await queue.expectLoadedAsStored();
    }
  });
}
