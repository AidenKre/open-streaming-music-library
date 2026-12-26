// Previews that are refused: their source, or the output they ask for.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/audio_preview.dart';
import 'package:frontend/playback/audio_focus.dart';
import 'package:frontend/playback/playback_engine.dart';

import '../helpers/fake_audio_focus.dart' show RelinquishingOwner;
import '../helpers/preview_harness.dart';

const _first = StagedUploadPreview('i1');
const _second = LibraryTrackPreview('t2');

void main() {
  _notSoundedTests();
  _soundedTest();
  _outputRefusedTest();
  _startRefusedTest();
  _endedDuringInterruptionTests();
}

/// A library that plays, and holds the output, before any preview.
Future<(PreviewHarness, RelinquishingOwner)> _musicPlays() async {
  final harness = PreviewHarness();
  final library = RelinquishingOwner('queue');
  harness.focus.bind(AudioOutput.queue, library);
  expect(await harness.focus.beforePlay(AudioOutput.queue), isTrue);
  return (harness, library);
}

/// The first preview loads: the library has paused for it.
Future<void> _loadFirst(
  PreviewHarness harness,
  RelinquishingOwner library,
) async {
  final loads = harness.startLoading(
    () => unawaited(harness.player.play(_first)),
  );
  await library.asked;
  library.acknowledge();
  await loads;
  expect(harness.focus.holder, AudioOutput.preview);
}

Future<void> _refuseSecond(PreviewHarness harness) async {
  harness.offline = true;
  await harness.player.play(_second);
  expect(harness.playerState.status, PreviewStatus.needsConnection);
  expect(harness.playerState.source, _second);
}

/// A call or an alarm comes and goes, and the server can be reached again.
void _interrupt(PreviewHarness harness) {
  harness.offline = false;
  harness.player.onInterruptionBegan();
  harness.player.onInterruptionEnded(shouldResume: true);
}

void _notSoundedTests() {
  test('refused while the first one loads: the library plays on, and the end '
      'of an interruption starts no preview', () async {
    final (harness, library) = await _musicPlays();
    await _loadFirst(harness, library);
    await _refuseSecond(harness);
    expect(harness.focus.holder, AudioOutput.queue);
    expect(harness.focus.yieldedBy(AudioOutput.queue), isFalse);
    expect(library.returns, 1);

    _interrupt(harness);
    expect(harness.playerState.status, PreviewStatus.needsConnection);
    harness.engine.finishLoad(const Duration(seconds: 30));
    await harness.player.close();
    expect(harness.engine.plays, 0);
    expect(library.returns, 1);
  });

  test('refused while the library is still asked to stop for the first one: '
      'the library plays on, and stopping late changes nothing', () async {
    final (harness, library) = await _musicPlays();
    final first = harness.player.play(_first);
    await library.asked;
    await _refuseSecond(harness);
    expect(library.returns, 1);

    library.acknowledge();
    await first;
    expect(harness.focus.holder, AudioOutput.queue);
    expect(harness.playerState.status, PreviewStatus.needsConnection);
    expect(harness.engines, isEmpty);
  });
}

void _soundedTest() {
  test('refused after the first one sounded: the library stays paused, the '
      'end of an interruption starts no preview, and Resume does', () async {
    final (harness, library) = await _musicPlays();
    await _loadFirst(harness, library);
    harness.engine.finishLoad(const Duration(seconds: 30));
    await harness.until(PreviewStatus.playing);
    await _refuseSecond(harness);
    expect(harness.focus.holder, AudioOutput.preview);
    expect(library.returns, 0);

    _interrupt(harness);
    expect(harness.playerState.status, PreviewStatus.needsConnection);

    await harness.startLoading(() => unawaited(harness.player.resume()));
    expect(harness.engine.loads.last.path, '/tracks/t2/stream');
  });
}

void _outputRefusedTest() {
  test('a preview for which the library could not stop has failed, and the '
      'end of an interruption does not start it', () async {
    final (harness, library) = await _musicPlays();
    final preview = harness.player.play(_first);
    await library.asked;
    library.fail(StateError('the library could not stop'));
    await preview;
    expect(harness.playerState.status, PreviewStatus.failed);
    expect(harness.focus.holder, AudioOutput.queue);

    _interrupt(harness);
    expect(harness.playerState.status, PreviewStatus.failed);
    expect(harness.engines, isEmpty);
  });
}

void _endedDuringInterruptionTests() {
  test('a preview that fails to load during an interruption stays failed when '
      'the interruption ends', () async {
    final (harness, library) = await _musicPlays();
    await _loadFirst(harness, library);
    harness.player.onInterruptionBegan();
    harness.engine.failLoad();
    await harness.until(PreviewStatus.failed);

    harness.player.onInterruptionEnded(shouldResume: true);
    await pumpEventQueue();
    expect(harness.playerState.status, PreviewStatus.failed);
    expect(harness.engine.loads, hasLength(1));
  });
}

void _startRefusedTest() {
  const wanted = EngineTransportState(true, EngineProcessingState.ready);
  const paused = EngineTransportState(false, EngineProcessingState.ready);

  test('a start that the engine takes back shows the preview paused; the late '
      'report of a load does not', () async {
    final preview = PreviewHarness();
    await preview.startPlaying(() => unawaited(preview.player.play(_first)));
    preview.engine.emit(paused);
    await pumpEventQueue();
    expect(preview.playerState.status, PreviewStatus.playing);

    preview.engine.emit(wanted);
    preview.engine.emit(paused);
    await pumpEventQueue();
    expect(preview.playerState.status, PreviewStatus.paused);
  });
}
