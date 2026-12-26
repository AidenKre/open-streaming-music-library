// A Stop of the operating system: the sound ends, the queue and its place stay.
import 'package:audio_service/audio_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/playback/audio_dependencies.dart';
import 'package:frontend/playback/audio_focus.dart';
import 'package:frontend/playback/now_playing_publisher.dart';
import 'package:frontend/playback/playback_engine.dart';
import 'package:frontend/playback/playback_requests.dart';

import '../helpers/fake_audio_focus.dart';
import '../helpers/running_queue.dart';
import '../helpers/server_binding.dart';

const _place = Duration(seconds: 40);

void main() {
  _stopTests();
  _otherServerTest();
  _afterStopTests();
  _undoTests();
  _reportTests();
  _resumeByItselfTests();
}

/// The queue `a b c`, playing [_place] into `b`.
Future<RunningQueue> _playingB() async {
  final queue = await RunningQueue.create(['a', 'b', 'c', 'd', 'x']);
  queue.container.listen(nowPlayingPublisherProvider, (_, _) {});
  await queue.start(['a', 'b', 'c'], at: 'b');
  await queue.playTo(_place);
  return queue;
}

/// Expects that `b` sounds from [_place], loaded once since [loads].
void _expectPlaysOn(RunningQueue queue, {required int loads}) {
  expect(queue.shown, ('b', _place, true));
  expect(queue.engine.wantsPlaying, isTrue);
  expect(queue.engine.seedCalls, hasLength(loads + 1));
  expect(queue.engine.seedCalls.last.initialPosition, _place);
  expect(queue.engine.currentUuid, 'b');
}

void _stopTests() {
  test('the queue stays at its track and position, the media controls hear '
      'that nothing plays, and Play goes on from there', () async {
    final queue = await _playingB();
    expect(queue.mediaSession.mediaItem.value?.id, 'b');

    await queue.player.stop();
    await queue.settled();
    expect(queue.engine.wantsPlaying, isFalse);
    expect(await queue.uuids(), ['a', 'b', 'c']);
    expect(await queue.storedPlace(), ('b', 40000));
    expect(queue.shown, ('b', _place, false));
    final told = queue.mediaSession.playbackState.value;
    expect(told.processingState, AudioProcessingState.idle);
    expect(told.playing, isFalse);
    expect(queue.mediaSession.mediaItem.value, isNull);

    final loads = queue.engine.seedCalls.length;
    await queue.player.resume();
    _expectPlaysOn(queue, loads: loads);
    expect(queue.mediaSession.mediaItem.value?.id, 'b');
    expect(queue.mediaSession.playbackState.value.playing, isTrue);
  });

  test('a second Stop keeps the place of the first', () async {
    final queue = await _playingB();
    await queue.player.stop();
    queue.engine.emitPosition(Duration.zero);
    await pumpEventQueue();
    await queue.player.stop();
    expect(await queue.storedPlace(), ('b', 40000));
    final loads = queue.engine.seedCalls.length;
    await queue.player.togglePlayPause();
    _expectPlaysOn(queue, loads: loads);
  });

  test('a list that is still being prepared does not start, and the queue '
      'before it stays', () async {
    final queue = await _playingB();
    final preparing = queue.request(
      const PlayList(['d'], 0, ListSource('search')),
    );
    await queue.player.stop();
    expect(await preparing, isA<Superseded>());
    expect(await queue.storedQueues(), ['abc']);
    expect(await queue.storedPlace(), ('b', 40000));
    expect(queue.shown, ('b', _place, false));
  });
}

void _otherServerTest() {
  test('a Stop after another server at the address ended the stream saves '
      'where the track stood', () async {
    final queue = await _playingB();
    await verifyGate(queue.gate, url: 'http://s', instanceId: 'another');
    await pumpEventQueue();
    await queue.settled();
    expect(queue.engine.stopCalls, 1);
    queue.engine.emitPosition(Duration.zero);
    await pumpEventQueue();

    await queue.player.stop();
    expect(await queue.storedPlace(), ('b', 40000));
    final loads = queue.engine.seedCalls.length;
    await queue.player.resume();
    _expectPlaysOn(queue, loads: loads);
  });
}

void _afterStopTests() {
  test('another track and a seek work after a Stop', () async {
    final queue = await _playingB();
    await queue.player.stop();
    await queue.player.seek(const Duration(seconds: 5));
    expect(queue.shown, ('b', const Duration(seconds: 5), false));
    expect(
      queue.engine.seedCalls.last.initialPosition,
      const Duration(seconds: 5),
    );

    await queue.player.stop();
    await queue.player.skipNext();
    await queue.settled();
    expect(queue.state.playback.currentTrack?.uuidId, 'c');
    expect(queue.engine.wantsPlaying, isTrue);
    expect(await queue.storedPlace(), ('c', 0));
  });

  test('a track added after a Stop joins the queue, which stays at its '
      'place', () async {
    final queue = await _playingB();
    await queue.player.stop();
    await queue.addToQueue(['x']);
    expect(await queue.storedQueues(), ['abxc']);
    expect(queue.shown, ('b', _place, false));
    final loads = queue.engine.seedCalls.length;
    await queue.player.resume();
    _expectPlaysOn(queue, loads: loads);
    await queue.expectLoadedAsStored();
  });
}

void _undoTests() {
  test('an Undo of Play next and of Clear work on a stopped queue', () async {
    final queue = await _playingB();
    final receipt = await queue.playNext(['x']);
    await queue.player.stop();
    await queue.player.undoPlayNext(receipt);
    expect(await queue.uuids(), ['a', 'b', 'c']);

    await queue.player.resume();
    await queue.playNext(['d', 'x']);
    final cleared = await queue.player.clearManual();
    await queue.player.stop();
    await queue.player.restoreCleared(cleared!);
    await queue.settled();
    expect(await queue.uuids(), ['a', 'b', 'd', 'x', 'c']);
    expect(queue.shown, ('b', _place, false));

    final loads = queue.engine.seedCalls.length;
    await queue.player.resume();
    _expectPlaysOn(queue, loads: loads);
    await queue.expectLoadedAsStored();
  });
}

void _reportTests() {
  test('what a stopped engine reports does not move the place', () async {
    final queue = await _playingB();
    await queue.player.stop();
    queue.engine
      ..emitPosition(Duration.zero)
      ..emitPlayerState(
        const EngineTransportState(false, EngineProcessingState.ready),
      )
      ..emitSourceFailure();
    await pumpEventQueue();
    // Long enough for the next save of the position.
    queue.clock.advance(const Duration(seconds: 6));
    queue.engine.emitPosition(const Duration(milliseconds: 1));
    await pumpEventQueue();
    await queue.settled();

    expect(queue.shown, ('b', _place, false));
    expect(await queue.storedPlace(), ('b', 40000));
    expect(
      queue.mediaSession.playbackState.value.processingState,
      AudioProcessingState.idle,
    );
  });

  test('a track the engine had moved on to before the Stop is the place, from '
      'its start', () async {
    final queue = await _playingB();
    queue.engine.playOnTo((await queue.itemIds()).last);
    await queue.player.stop();
    await pumpEventQueue();
    await queue.settled();
    expect(await queue.storedPlace(), ('c', 0));

    await queue.player.resume();
    expect(queue.shown, ('c', Duration.zero, true));
    expect(queue.engine.seedCalls.last.initialPosition, Duration.zero);
  });
}

void _resumeByItselfTests() {
  test('neither the end of an interruption nor a preview that hands the output '
      'back plays a stopped queue', () async {
    final queue = await _playingB();
    queue.player.onInterruptionBegan();
    await queue.settled();
    await queue.player.stop();
    final plays = queue.engine.playCalls;
    queue.player.onInterruptionEnded(shouldResume: true);
    await queue.settled();
    expect(queue.engine.playCalls, plays);

    await queue.player.resume();
    final focus = queue.container.read(audioFocusProvider);
    expect(await focus.beforePlay(AudioOutput.queue), isTrue);
    focus.bind(AudioOutput.preview, RelinquishingOwner('preview'));
    expect(await focus.acquire(AudioOutput.preview), isTrue);
    await queue.player.stop();
    final playsBefore = queue.engine.playCalls;
    focus.handBack(AudioOutput.preview);
    await pumpEventQueue();
    await queue.settled();
    expect(queue.engine.playCalls, playsBefore);
    expect(await queue.storedPlace(), ('b', 40000));
  });
}
