import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/playback/audio_state.dart';

import '../player_harness.dart';

/// Seeks that are released while the player is still busy with one.
void main() {
  _nearTests();
  _failureTests();
  _otherEntryTests();
  _manyStepsTests();
}

/// A player at 1:00 of a track whose seeks take until they are answered.
class _SlowPlayer {
  _SlowPlayer() {
    _holdNext();
  }

  final harness = PlayerHarness(playing: _at(60));

  /// Answers the seek that runs. The one after it waits for the next answer.
  late Completer<void> _answer;

  List<String> get calls => harness.player.calls;

  void _holdNext() {
    _answer = Completer<void>();
    harness.player.seekAnswer = _answer.future;
  }

  void release(int seconds) => harness.commands
    ..startSeek()
    ..dragSeek(Duration(seconds: seconds))
    ..releaseSeek();

  Future<void> answer({Error? error}) async {
    final running = _answer;
    _holdNext();
    error == null ? running.complete() : running.completeError(error);
    await pumpEventQueue();
  }
}

/// The player at [seconds] of the queue entry [itemId].
AudioState _at(int seconds, {int itemId = 1}) =>
    playingAt(Duration(seconds: seconds), itemId: itemId);

void _nearTests() {
  test('a waiting place next to where the player is meanwhile is still sent, '
      'for the running seek leads away from it', () async {
    final player = _SlowPlayer()
      ..release(90)
      ..release(61);
    await player.harness.report(_at(61));
    expect(player.calls, ['seek 90000']);

    await player.harness.report(_at(90));
    expect(player.harness.position, const Duration(seconds: 61));
    await player.answer();
    expect(player.calls, ['seek 90000', 'seek 61000']);
    expect(player.harness.position, const Duration(seconds: 61));
  });
}

void _failureTests() {
  test('a seek that fails is followed by the waiting one', () async {
    final player = _SlowPlayer()
      ..release(90)
      ..release(100)
      ..release(110);
    expect(player.calls, ['seek 90000']);

    await player.answer(error: StateError('seek refused'));
    expect(player.calls, ['seek 90000', 'seek 110000']);
    expect(player.harness.position, const Duration(seconds: 110));

    await player.answer(error: StateError('seek refused'));
    expect(player.harness.position, const Duration(minutes: 1));
    player.release(120);
    expect(player.calls.last, 'seek 120000');
  });
}

void _otherEntryTests() {
  test('a waiting place is dropped with its queue entry, and one of the next '
      'entry is sent', () async {
    final player = _SlowPlayer()
      ..release(90)
      ..release(100);
    await player.harness.report(_at(2, itemId: 2));
    expect(player.harness.position, const Duration(seconds: 2));
    await player.answer();
    expect(player.calls, ['seek 90000']);

    player
      ..release(30)
      ..release(40);
    await player.answer();
    expect(player.calls, ['seek 90000', 'seek 30000', 'seek 40000']);
    expect(player.harness.player.soughtEntries, [1, 2, 2]);
  });

  test('a waiting place is dropped with its queue entry also while no view '
      'listens', () async {
    final player = _SlowPlayer()
      ..release(90)
      ..release(100);
    player.harness.positionView.close();
    await player.harness.report(_at(2, itemId: 2));
    await player.answer();
    expect(player.calls, ['seek 90000']);
  });
}

void _manyStepsTests() {
  test('over many places only one seek runs at a time, and each answer sends '
      'the last place released until then', () async {
    final player = _SlowPlayer();
    for (final (released, sent) in const [
      ([70], 'seek 70000'), // nothing runs yet
      ([75, 80, 85], 'seek 85000'),
      ([80], 'seek 80000'),
      ([90, 20], 'seek 20000'),
      ([25, 30, 35, 40], 'seek 40000'),
    ]) {
      final before = player.calls.length;
      released.forEach(player.release);
      if (before > 0) {
        expect(player.calls, hasLength(before), reason: 'one runs');
        await player.answer();
      }
      expect(player.calls, hasLength(before + 1));
      expect(player.calls.last, sent);
      expect(player.harness.position, Duration(seconds: released.last));
    }

    await player.answer();
    expect(player.calls, hasLength(5), reason: 'nothing waits any more');
  });
}
