import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/player/player_viewmodel.dart';
import 'package:frontend/playback/audio_state.dart';

import '../player_harness.dart';

const _tenSeconds = Duration(seconds: 10);
const _fortySeconds = Duration(seconds: 40);

void main() {
  _positionTests();
  _dragTests();
  _heldTargetTests();
  _droppedTargetTests();
  _otherTrackTests();
  _soughtEntryTests();
  _notSeekableTests();
  _cancelTests();
  _shorterLengthTests();
}

PlayerHarness _playingAtTenSeconds() =>
    PlayerHarness(playing: playingAt(_tenSeconds));

void _drag(PlayerHarness harness, Duration target) => harness.commands
  ..startSeek()
  ..dragSeek(target)
  ..releaseSeek();

void _positionTests() {
  test('the position is told once a second, and alone', () async {
    final harness = _playingAtTenSeconds();

    for (final milliseconds in [10900, 11100, 11900, 12000]) {
      await harness.report(playingAt(Duration(milliseconds: milliseconds)));
    }

    expect(harness.newPositions, const [
      Duration(seconds: 11),
      Duration(seconds: 12),
    ]);
    _drag(harness, _fortySeconds);
    await harness.container.pump();
    expect(harness.position, _fortySeconds);
    expect(
      harness.newStates,
      isEmpty,
      reason: 'neither the time nor a drag changes the transport',
    );
  });

  test('the position is zero while nothing plays', () async {
    final harness = _playingAtTenSeconds();
    expect(harness.position, _tenSeconds);

    await harness.report(
      const AudioState(playback: PlaybackSlice(position: _tenSeconds)),
    );
    expect(harness.position, Duration.zero);
  });
}

void _dragTests() {
  test('a drag shows the finger and sends one seek, on release', () async {
    final harness = _playingAtTenSeconds();

    harness.commands
      ..startSeek()
      ..dragSeek(const Duration(seconds: 70))
      ..dragSeek(const Duration(milliseconds: 47800));
    await harness.report(playingAt(const Duration(seconds: 12)));

    expect(harness.position, const Duration(seconds: 47));
    expect(harness.player.calls, isEmpty);

    harness.commands
      ..releaseSeek()
      ..releaseSeek();
    expect(harness.player.calls, ['seek 47800']);
  });

  test(
    'a press that never moves holds the position and sends nothing',
    () async {
      final harness = _playingAtTenSeconds();

      harness.commands.startSeek();
      await harness.report(playingAt(const Duration(seconds: 12)));
      expect(harness.position, _tenSeconds);

      harness.commands.releaseSeek();
      expect(harness.position, const Duration(seconds: 12));
      expect(harness.player.calls, isEmpty);
    },
  );

  test('a drag that was not started is ignored', () {
    final harness = _playingAtTenSeconds();

    harness.commands
      ..dragSeek(_fortySeconds)
      ..releaseSeek();

    expect(harness.position, _tenSeconds);
    expect(harness.player.calls, isEmpty);
  });

  test('a drag outside the track stops at its ends', () async {
    const end = Duration(minutes: 3);
    final harness = _playingAtTenSeconds();

    harness.commands
      ..startSeek()
      ..dragSeek(const Duration(seconds: -5));
    expect(harness.position, Duration.zero);

    harness.commands.dragSeek(const Duration(minutes: 4));
    expect(harness.position, end);

    harness.commands.releaseSeek();
    expect(harness.player.calls, ['seek 180000']);
    await harness.report(playingAt(end));
    expect(harness.position, end);
  });
}

void _heldTargetTests() {
  const ahead = (from: 10000, still: 38400, near: 38600, shown: 38);
  const back = (from: 90000, still: 41600, near: 41400, shown: 41);
  for (final (name, way) in [('ahead', ahead), ('back', back)]) {
    test(
      'a seek $name shows its target until the player is within 1.5 s',
      () async {
        final harness = PlayerHarness(
          playing: playingAt(Duration(milliseconds: way.from)),
        );
        Future<Duration> shownAt(int milliseconds) async {
          await harness.report(playingAt(Duration(milliseconds: milliseconds)));
          return harness.position;
        }

        _drag(harness, _fortySeconds);

        expect(harness.position, _fortySeconds);
        expect(await shownAt(way.from + 1000), _fortySeconds);
        expect(await shownAt(way.still), _fortySeconds);
        expect(await shownAt(way.near), Duration(seconds: way.shown));
        expect(
          await shownAt(60000),
          const Duration(minutes: 1),
          reason: 'the target is given up for good',
        );
      },
    );
  }

  test('a target reached while no view listens is given up', () async {
    final harness = _playingAtTenSeconds();
    final answer = Completer<void>();
    harness.player.seekAnswer = answer.future;
    _drag(harness, _fortySeconds);

    harness.positionView.close();
    await harness.report(playingAt(_fortySeconds));
    answer.complete();
    await pumpEventQueue();
    await harness.report(playingAt(const Duration(seconds: 60)));

    expect(harness.position, const Duration(minutes: 1));
  });
}

void _droppedTargetTests() {
  test('a seek that fails shows the position of the player again', () async {
    final harness = _playingAtTenSeconds();
    final answer = Completer<void>();
    harness.player.seekAnswer = answer.future;

    _drag(harness, _fortySeconds);
    expect(harness.position, _fortySeconds);

    answer.completeError(StateError('seek refused'));
    await harness.until(playerPositionProvider, _tenSeconds);
    expect(harness.player.calls, ['seek 40000']);
  });

  test('a late failure drops neither a newer target nor a drag', () async {
    final harness = _playingAtTenSeconds();
    final first = Completer<void>();
    final second = Completer<void>();
    // Its listener comes after the one of the code that sent the seek.
    Future<void> refuse(Completer<void> answer) async {
      answer.completeError(StateError('seek refused'));
      await expectLater(answer.future, throwsStateError);
    }

    harness.player.seekAnswer = first.future;
    _drag(harness, _fortySeconds);
    harness.player.seekAnswer = second.future;
    _drag(harness, const Duration(seconds: 90));
    await refuse(first);
    expect(harness.position, const Duration(seconds: 90));

    harness.commands
      ..startSeek()
      ..dragSeek(const Duration(seconds: 70));
    await refuse(second);
    expect(harness.position, const Duration(seconds: 70));

    harness.player.seekAnswer = null;
    harness.commands.releaseSeek();
    expect(harness.player.calls, ['seek 40000', 'seek 90000', 'seek 70000']);
  });
}

void _otherTrackTests() {
  final nextTracks = {
    'another song': playingAt(
      const Duration(seconds: 3),
      track: playerTrack('second'),
      itemId: 2,
    ),
    'the same song, queued twice': playingAt(
      const Duration(seconds: 3),
      itemId: 2,
    ),
  };
  for (final MapEntry(key: name, value: next) in nextTracks.entries) {
    test('$name drops the target of a seek', () async {
      final harness = _playingAtTenSeconds();
      _drag(harness, _fortySeconds);
      expect(harness.position, _fortySeconds);

      await harness.report(next);
      expect(harness.position, const Duration(seconds: 3));
    });

    test('$name ends a drag, which then sends nothing', () async {
      final harness = _playingAtTenSeconds();
      harness.commands
        ..startSeek()
        ..dragSeek(_fortySeconds);
      expect(harness.position, _fortySeconds);

      await harness.report(next);
      expect(harness.position, const Duration(seconds: 3));

      harness.commands
        ..dragSeek(const Duration(seconds: 50))
        ..releaseSeek();
      expect(harness.position, const Duration(seconds: 3));
      expect(harness.player.calls, isEmpty);
    });
  }
}

void _soughtEntryTests() {
  test('a seek names the queue entry that was dragged in', () async {
    final harness = _playingAtTenSeconds();
    _drag(harness, _fortySeconds);
    await harness.report(playingAt(_tenSeconds, itemId: 7));
    _drag(harness, _fortySeconds);

    expect(harness.player.soughtEntries, [1, 7]);
  });
}

void _notSeekableTests() {
  final notSeekable = {
    'a track of unknown length': playingAt(
      _tenSeconds,
      track: playerTrack('first', length: null),
    ),
    'a track of no length': playingAt(
      _tenSeconds,
      track: playerTrack('first', length: Duration.zero),
    ),
    'no track': const AudioState(),
  };
  for (final MapEntry(key: name, value: playing) in notSeekable.entries) {
    test('$name cannot be sought in', () {
      final harness = PlayerHarness(playing: playing);
      final before = harness.position;

      harness.commands
        ..startSeek()
        ..dragSeek(_fortySeconds);
      expect(harness.position, before);
      harness.commands.releaseSeek();

      expect(harness.position, before);
      expect(harness.player.calls, isEmpty);
      expect(harness.state.track?.canSeek, isNot(true));
    });
  }
}

void _cancelTests() {
  test('a cancelled drag follows the player again and sends nothing', () async {
    final harness = _playingAtTenSeconds();
    harness.commands
      ..startSeek()
      ..dragSeek(_fortySeconds)
      ..cancelSeek();
    expect(harness.position, _tenSeconds);

    await harness.report(playingAt(const Duration(seconds: 12)));
    expect(harness.position, const Duration(seconds: 12));

    harness.commands
      ..dragSeek(_fortySeconds)
      ..releaseSeek();
    expect(harness.position, const Duration(seconds: 12));
    expect(harness.player.calls, isEmpty);
  });

  test('a cancelled drag leaves the seek before it on its way', () async {
    final harness = _playingAtTenSeconds();
    _drag(harness, _fortySeconds);
    harness.commands
      ..startSeek()
      ..dragSeek(const Duration(seconds: 70))
      ..cancelSeek();
    expect(harness.position, _fortySeconds);

    await harness.report(playingAt(_fortySeconds));
    await harness.report(playingAt(const Duration(seconds: 41)));
    expect(harness.position, const Duration(seconds: 41));
    expect(harness.player.calls, ['seek 40000']);
  });
}

void _shorterLengthTests() {
  const librarySays = Duration(minutes: 5);
  const measured = Duration(minutes: 4, seconds: 50);
  const nearTheEnd = Duration(minutes: 4, seconds: 58);
  PlayerHarness playingLong() => PlayerHarness(
    playing: playingAt(
      _tenSeconds,
      track: playerTrack('first', length: librarySays),
    ),
  );

  /// The player reaches the end and, repeating the track, starts it again.
  Future<void> expectFollowed(PlayerHarness harness) async {
    await harness.report(playingAt(measured, measured: measured));
    expect(harness.position, measured);
    await harness.report(
      playingAt(const Duration(seconds: 3), measured: measured),
    );
    expect(harness.position, const Duration(seconds: 3));
  }

  test('a track that turns out shorter during a drag is sought in no further '
      'than its end, and followed from there', () async {
    final harness = playingLong();
    harness.commands
      ..startSeek()
      ..dragSeek(nearTheEnd);
    expect(harness.position, nearTheEnd);

    await harness.report(playingAt(_tenSeconds, measured: measured));
    expect(harness.position, measured);

    harness.commands.releaseSeek();
    expect(harness.position, measured);
    expect(harness.player.calls, ['seek 290000']);
    await expectFollowed(harness);
  });

  test('a track that turns out shorter after the release is followed from its '
      'end', () async {
    final harness = playingLong();
    _drag(harness, nearTheEnd);
    expect(harness.player.calls, ['seek 298000']);

    await harness.report(playingAt(_tenSeconds, measured: measured));
    expect(harness.position, measured);
    await expectFollowed(harness);
  });

  test('a position past the end is shown as the end', () async {
    final harness = playingLong();
    await harness.report(playingAt(nearTheEnd, measured: measured));
    expect(harness.position, measured);
  });
}
