import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/player/player_viewmodel.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/playback/audio_state.dart';

import '../helpers/run_async_until.dart';
import '../helpers/running_queue.dart';

/// Seeks that the audio player takes its time for. The queue player does not
/// wait for them.
void main() {
  _placeTests();
  _manySeeksTests();
  _endlessSeekTests();
}

/// The queue a b that plays `a`, with a view that shows the position.
class _SlowAudio {
  _SlowAudio._(this.queue);

  static Future<_SlowAudio> create() async {
    final queue = await RunningQueue.create(['a', 'b']);
    await queue.start(['a', 'b'], at: 'a');
    queue.container.listen(playerPositionProvider, (_, _) {});
    return _SlowAudio._(queue);
  }

  final RunningQueue queue;

  int get shown => queue.container.read(playerPositionProvider).inSeconds;

  PlayerCommands get commands => queue.container.read(playerCommandsProvider);

  /// Seeks to [seconds] and returns what ends that seek in the audio player.
  Future<Completer<bool>> seek(int seconds) async {
    final applied = queue.engine.appliedGate = Completer<bool>();
    commands
      ..startSeek()
      ..dragSeek(Duration(seconds: seconds))
      ..releaseSeek();
    await waitForEmission<AudioState>(
      subscribe: (onValue) => queue.container
          .listen(
            queuePlayerProvider,
            (_, state) => onValue(state),
            fireImmediately: true,
          )
          .close,
      matches: (state) => state.playback.position.inSeconds == seconds,
    );
    // The view hears of it, and the queue player ends its own part.
    await queue.container.pump();
    await pumpEventQueue();
    return applied;
  }

  Future<void> report(int seconds) async {
    queue.engine.emitPosition(Duration(seconds: seconds));
    await pumpEventQueue();
  }
}

void _placeTests() {
  test('after a second seek the first one no longer moves the position, also '
      'as it ends, and a held key goes on from the second', () async {
    final audio = await _SlowAudio.create();
    final first = await audio.seek(40);
    final second = await audio.seek(100);
    await audio.report(40);
    expect(audio.shown, 100);

    first.complete(true);
    await audio.report(40);
    expect(audio.shown, 100);
    audio.commands.startSeek();
    expect(audio.shown, 100, reason: 'where the next step begins');
    audio.commands.cancelSeek();

    second.complete(true);
    await audio.report(101);
    expect(audio.shown, 101);
  });
}

void _manySeeksTests() {
  test('over many seeks the newest place is shown until the audio player is '
      'there, in whatever order the seeks end', () async {
    final audio = await _SlowAudio.create();
    for (final places in const [
      [40, 100],
      [10, 90, 20],
      [170, 5, 60, 30],
    ]) {
      final seeks = [for (final place in places) await audio.seek(place)];
      for (final (index, seek) in seeks.reversed.skip(1).indexed) {
        await audio.report(places.first);
        expect(audio.shown, places.last, reason: '$places, $index ended');
        seek.complete(index.isEven);
      }
      seeks.last.complete(true);
      await audio.report(places.last + 3);
      expect(audio.shown, places.last + 3, reason: '$places');
    }
  });
}

void _endlessSeekTests() {
  test('a seek that never ends keeps its place on the screen and holds up '
      'neither Pause nor Next', () async {
    final audio = await _SlowAudio.create();
    final queue = audio.queue;
    final [_, b] = await queue.itemIds();
    await audio.seek(100);
    await audio.report(40);
    expect(audio.shown, 100);

    await queue.player.pause();
    expect(queue.state.playback.playWhenReady, isFalse);
    await queue.skipNext();
    expect(queue.state.queue.currentItemId, b);
    expect(audio.shown, 0);
  });
}
