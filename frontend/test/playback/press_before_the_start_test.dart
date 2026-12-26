// A press of Play that starts the closed app: it comes before the player is
// connected, or before the saved queue is shown.
import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/playback/playback_requests.dart';
import 'package:frontend/playback/playback_wiring.dart';
import 'package:frontend/services/session_readiness.dart';

import '../helpers/running_queue.dart';

const _at = Duration(seconds: 40);

void main() {
  _pressStartsTests();
  _pressDroppedTests();
  _anotherQueueTest();
  _pausedMeanwhileTests();
}

/// The app just started, the session not ready, with `a b` saved at `b`.
Future<RunningQueue> _starting({bool offline = false}) => RunningQueue.create(
  ['a', 'b', 'c'],
  saved: const SavedPlace(['a', 'b'], at: 'b', position: _at),
  offline: offline,
  readiness: SessionReadiness(),
);

void _connect(RunningQueue queue) =>
    queue.container.listen(playbackWiringProvider, (_, _) {});

Future<void> _becomeReady(RunningQueue queue) async {
  await queue.becomeReady();
  await pumpEventQueue();
  await queue.settled();
}

void _pressStartsTests() {
  for (final connected in [false, true]) {
    test(
      'a headset press ${connected ? 'before the saved queue is shown' : ''
                'before the player is connected'} starts it',
      () async {
        final queue = await _starting();
        if (connected) _connect(queue);
        unawaited(queue.mediaSession.click(MediaButton.media));
        if (!connected) _connect(queue);

        await _becomeReady(queue);

        expect(queue.shown, ('b', _at, true));
        expect(queue.engine.wantsPlaying, isTrue);
      },
    );
  }
}

/// The app after Play was pressed as it started, with [then] done after the
/// press.
Future<RunningQueue> _pressed({
  required bool connected,
  Future<void> Function(RunningQueue)? then,
}) async {
  final queue = await _starting();
  if (connected) _connect(queue);
  unawaited(queue.mediaSession.play());
  if (then != null) unawaited(then(queue));
  if (!connected) _connect(queue);
  await _becomeReady(queue);
  return queue;
}

void _pressDroppedTests() {
  final drops = <String, Future<void> Function(RunningQueue)>{
    'a pause follows it': (queue) => queue.mediaSession.pause(),
    'a Stop follows it': (queue) => queue.mediaSession.stop(),
    'another list is asked for': (queue) async =>
        queue.player.admitReplacement(),
    'the headphones are unplugged': (queue) async =>
        queue.player.onBecameNoisy(),
    'the start takes too long': (queue) async =>
        queue.clock.advance(const Duration(seconds: 31)),
  };
  for (final connected in [false, true]) {
    for (final MapEntry(key: name, value: drop) in drops.entries) {
      // Before the connection only the system's own controls are heard.
      if (!connected && !name.endsWith('follows it')) continue;
      test('a press ${connected ? 'while' : 'before'} the player is connected '
          'starts the saved queue, but not when $name', () async {
        final kept = await _pressed(connected: connected);
        expect(kept.shown, ('b', _at, true));

        final dropped = await _pressed(connected: connected, then: drop);
        expect(dropped.shown, ('b', _at, false));
        expect(dropped.engine.playCalls, 0);
      });
    }
  }
}

void _anotherQueueTest() {
  test('a press that waited plays, and does not pause a queue started '
      'meanwhile', () async {
    Future<void> click(RunningQueue queue) =>
        queue.mediaSession.click(MediaButton.media);
    final alone = await _starting();
    _connect(alone);
    unawaited(click(alone));
    await _becomeReady(alone);
    expect(alone.shown, ('b', _at, true));

    Future<RunningQueue> startedMeanwhile({required bool thenClicked}) async {
      final queue = await _starting();
      _connect(queue);
      unawaited(click(queue));
      await queue.container
          .read(playbackRequestsProvider)
          .submit(const PlayList(['c'], 0, ListSource('search')));
      if (thenClicked) await click(queue);
      await _becomeReady(queue);
      return queue;
    }

    final queue = await startedMeanwhile(thenClicked: false);
    expect(queue.shown, ('c', Duration.zero, true));
    expect(queue.engine.wantsPlaying, isTrue);

    final paused = await startedMeanwhile(thenClicked: true);
    expect(paused.shown, ('c', Duration.zero, false));
    expect(paused.engine.wantsPlaying, isFalse);
  });
}

void _pausedMeanwhileTests() {
  final pauses = <String, Future<void> Function(RunningQueue)>{
    'the button of the app': (queue) => queue.player.togglePlayPause(),
    'unplugged headphones': (queue) async => queue.player.onBecameNoisy(),
  };
  for (final MapEntry(key: name, value: pause) in pauses.entries) {
    test('a press that waited does not start a song that $name paused '
        'meanwhile', () async {
      final queue = await _starting();
      _connect(queue);
      unawaited(queue.mediaSession.click(MediaButton.media));
      await queue.container
          .read(playbackRequestsProvider)
          .submit(const PlayList(['c'], 0, ListSource('search')));
      await pause(queue);
      await _becomeReady(queue);

      expect(queue.shown, ('c', Duration.zero, false));
      expect(queue.engine.wantsPlaying, isFalse);
    });
  }

  test('a press after a pause starts the saved queue', () async {
    final queue = await _starting();
    _connect(queue);
    unawaited(queue.mediaSession.play());
    unawaited(queue.mediaSession.pause());
    unawaited(queue.mediaSession.play());
    await _becomeReady(queue);

    expect(queue.shown, ('b', _at, true));
    expect(queue.engine.wantsPlaying, isTrue);
  });
}
