import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/audio_preview.dart';
import 'package:frontend/playback/audio_focus.dart';
import 'package:frontend/playback/playback_engine.dart';
import 'package:frontend/playback/preview_player.dart';

import '../helpers/fake_audio_focus.dart' show RelinquishingOwner;
import '../helpers/preview_harness.dart';

const _first = StagedUploadPreview('first');
const _second = LibraryTrackPreview('second');
const _tenSeconds = Duration(seconds: 10);
const _end = Duration(seconds: 30);

void main() {
  _positionTests();
  _seekTests();
  _notLoadedTests();
  _takenWhilePausedTests();
  _finishedTests();
  _pausedAfterTheEndTests();
  _keptPositionTests();
}

/// A preview of [_first], 30 seconds long, that plays.
Future<PreviewHarness> _playing() async {
  final harness = PreviewHarness();
  await harness.startPlaying(() => harness.player.play(_first));
  return harness;
}

/// The same preview once it reached its end.
Future<PreviewHarness> _finished() async {
  final harness = await _playing();
  harness.engine
    ..emitPosition(_end)
    ..emit(const EngineTransportState(true, EngineProcessingState.completed));
  await harness.until(PreviewStatus.completed);
  return harness;
}

void _positionTests() {
  test('the position is unknown until the file is loaded', () async {
    final harness = PreviewHarness();
    await harness.startLoading(() => harness.player.play(_first));
    harness.engine.emitPosition(const Duration(seconds: 7));
    expect(harness.playerState.position, isNull);

    harness.engine.finishLoad(_end);
    await harness.until(PreviewStatus.playing);
    expect(harness.playerState.position, Duration.zero);
  });

  test('the position is told once a second, in whole seconds', () async {
    final harness = await _playing();
    final told = <Duration?>[];
    harness.container.listen(
      previewPlayerProvider,
      (_, next) => told.add(next.position),
    );

    for (final milliseconds in [400, 1000, 1200, 1900, 2100]) {
      harness.engine.emitPosition(Duration(milliseconds: milliseconds));
    }

    expect(told, const [Duration(seconds: 1), Duration(seconds: 2)]);
    expect(harness.playerState.duration, _end);
    expect(harness.playerState.status, PreviewStatus.playing);
  });

  test('the next preview does not start at the position of the last', () async {
    final harness = await _playing();
    harness.engine.emitPosition(_tenSeconds);
    expect(harness.playerState.position, _tenSeconds);

    await harness.startLoading(() => harness.player.play(_second));
    harness.engine.emitPosition(const Duration(seconds: 11));

    expect(harness.playerState.source, _second);
    expect(harness.playerState.position, isNull);
  });

  test('a position that arrives after close changes nothing', () async {
    final harness = await _playing();
    harness.engine.emitPosition(_tenSeconds);
    expect(harness.playerState.position, _tenSeconds);

    await harness.player.close();
    harness.engine.emitPosition(const Duration(seconds: 11));

    expect(harness.playerState, const PreviewState());
  });
}

void _seekTests() {
  test('a seek stays within the file and is shown at once', () async {
    final harness = await _playing();
    final shown = <Duration?>[];
    for (final target in const [
      Duration(milliseconds: 12700),
      Duration(seconds: -5),
      Duration(seconds: 31),
    ]) {
      await harness.player.seek(target);
      shown.add(harness.playerState.position);
    }

    expect(harness.engine.seeks, const [
      Duration(milliseconds: 12700),
      Duration.zero,
      _end,
    ]);
    expect(shown, const [Duration(seconds: 12), Duration.zero, _end]);
    expect(harness.playerState.status, PreviewStatus.playing);
  });

  test('a file of unknown length has no end to stop a seek at', () async {
    final harness = PreviewHarness();
    await harness.startPlaying(
      () => harness.player.play(_first),
      duration: null,
    );

    await harness.player.seek(const Duration(minutes: 9));

    expect(harness.engine.seeks, const [Duration(minutes: 9)]);
    expect(harness.playerState.position, const Duration(minutes: 9));
  });

  test('a seek in a paused preview leaves it paused', () async {
    final harness = await _playing();
    await harness.player.pause();

    await harness.player.seek(_tenSeconds);

    expect(harness.playerState.position, _tenSeconds);
    expect(harness.playerState.status, PreviewStatus.paused);
    expect(harness.engine.plays, 1);
  });
}

void _notLoadedTests() {
  test('a seek before the file is loaded does nothing', () async {
    final harness = PreviewHarness();
    await harness.player.seek(_tenSeconds);
    expect(harness.engines, isEmpty);

    await harness.startLoading(() => harness.player.play(_first));
    await harness.player.seek(_tenSeconds);
    expect(harness.playerState.position, isNull);

    harness.engine.finishLoad(_end);
    await harness.until(PreviewStatus.playing);
    expect(harness.engine.seeks, isEmpty);
    expect(harness.playerState.position, Duration.zero);

    await harness.startLoading(() => harness.player.play(_second));
    await harness.player.seek(_tenSeconds);
    expect(harness.engine.seeks, isEmpty);
    expect(harness.playerState.position, isNull);
  });

  test('a preview that the library stopped has no position', () async {
    final harness = await _playing();
    harness.focus.bind(AudioOutput.queue, RelinquishingOwner('queue'));
    harness.engine.emitPosition(_tenSeconds);

    expect(await harness.focus.beforePlay(AudioOutput.queue), isTrue);
    await harness.player.seek(const Duration(seconds: 20));
    harness.engine.emitPosition(const Duration(seconds: 11));

    expect(harness.playerState.status, PreviewStatus.idle);
    expect(harness.playerState.position, isNull);
    expect(harness.engine.seeks, isEmpty);
  });
}

void _takenWhilePausedTests() {
  test('a paused preview that the library stopped has no position', () async {
    final harness = await _playing();
    harness.focus.bind(AudioOutput.queue, RelinquishingOwner('queue'));
    harness.engine.emitPosition(_tenSeconds);
    await harness.player.pause();
    expect(harness.playerState.position, _tenSeconds);

    expect(await harness.focus.beforePlay(AudioOutput.queue), isTrue);

    expect(harness.playerState.status, PreviewStatus.idle);
    expect(harness.playerState.position, isNull);
  });
}

void _finishedTests() {
  test('a seek back in a finished preview plays on from there', () async {
    final harness = await _finished();
    expect(harness.playerState.position, _end);

    await harness.player.seek(_tenSeconds);

    expect(harness.playerState.status, PreviewStatus.playing);
    expect(harness.playerState.position, _tenSeconds);
    expect(harness.engine.plays, 2);
    expect(harness.engine.loads, hasLength(1));
  });

  test('a seek to the end of a finished preview leaves it finished', () async {
    final harness = await _finished();

    await harness.player.seek(const Duration(seconds: 31));

    expect(harness.playerState.status, PreviewStatus.completed);
    expect(harness.playerState.position, _end);
    expect(harness.engine.plays, 1);
  });

  test('a finished preview whose output the library took cannot be sought '
      'in', () async {
    final harness = await _finished();
    harness.focus.bind(AudioOutput.queue, RelinquishingOwner('queue'));

    final taken = harness.focus.beforePlay(AudioOutput.queue);
    harness.engine.emit(
      const EngineTransportState(false, EngineProcessingState.idle),
    );
    expect(await taken, isTrue);
    await harness.player.seek(_tenSeconds);

    expect(harness.playerState.status, PreviewStatus.completed);
    expect(harness.playerState.position, isNull);
    expect(harness.engine.seeks, isEmpty);
    expect(harness.engine.plays, 1);
  });
}

void _keptPositionTests() {
  test('a preview that gave the output back while it loaded resumes where '
      'it was sought to', () async {
    final harness = PreviewHarness();
    late Future<void> loaded;
    await harness.startLoading(() => loaded = harness.player.play(_first));
    await harness.player.pause();
    harness.engine.finishLoad(_end);
    await loaded;
    expect(harness.playerState.status, PreviewStatus.paused);
    expect(harness.playerState.position, Duration.zero);
    await harness.player.seek(_tenSeconds);
    expect(harness.playerState.position, _tenSeconds);

    await harness.startPlaying(() => unawaited(harness.player.resume()));

    expect(harness.engine.loads, hasLength(2));
    expect(harness.engine.seeks, const [_tenSeconds, _tenSeconds]);
    expect(harness.playerState.position, _tenSeconds);
  });

  test('a finished preview resumes from its start', () async {
    final harness = await _finished();

    await harness.startPlaying(() => unawaited(harness.player.resume()));

    expect(harness.engine.seeks, isEmpty);
    expect(harness.playerState.position, Duration.zero);
  });
}

void _pausedAfterTheEndTests() {
  test('a finished preview that is paused and then sought back plays, and '
      'unplugged headphones pause it', () async {
    final harness = await _finished();
    await harness.player.pause();
    expect(harness.playerState.status, PreviewStatus.completed);

    await harness.player.seek(_tenSeconds);
    const sounding = EngineTransportState(true, EngineProcessingState.ready);
    final heard = harness.engine.transportStates.firstWhere(
      (state) => state == sounding,
    );
    harness.engine.emit(sounding);
    await heard;
    expect(harness.playerState.status, PreviewStatus.playing);
    expect(harness.playerState.position, _tenSeconds);

    final pauses = harness.engine.pauses;
    harness.player.onBecameNoisy();
    expect(harness.engine.pauses, pauses + 1);
    expect(harness.playerState.status, PreviewStatus.paused);
  });
}
