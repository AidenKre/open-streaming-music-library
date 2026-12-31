import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/audio_preview.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/playback/audio_state.dart';
import 'package:frontend/services/server_binding_gate.dart';

import '../helpers/preview_harness.dart';

void main() {
  _appVolumeTests();
  _otherServerTests();
}

void _appVolumeTests() {
  group('the volume of a preview', () {
    AudioState at(double volume) =>
        AudioState(playback: PlaybackSlice(volume: volume));
    const source = StagedUploadPreview('i1');

    test('a preview starts at the volume of the app', () async {
      final preview = PreviewHarness();
      preview.container.read(queuePlayerProvider);
      preview.queue.report(at(0.2));

      await preview.startPlaying(() => unawaited(preview.player.play(source)));

      expect(preview.engine.volumes, [0.2]);
    });

    test('a preview follows the slider, and the next one starts where it '
        'stands then', () async {
      final preview = PreviewHarness();
      await preview.startPlaying(() => unawaited(preview.player.play(source)));
      final first = preview.engine;
      preview.container.read(queuePlayerProvider);

      preview.queue.report(at(0.7));
      await preview.container.pump();
      expect(first.volumes, [1.0, 0.7]);

      await preview.player.close();
      preview.queue.report(at(0.4));
      await preview.container.pump();
      await preview.startPlaying(() => unawaited(preview.player.play(source)));

      expect(preview.engine.volumes, [0.4]);
      expect(first.volumes, [1.0, 0.7], reason: 'it is gone');
    });
  });
}

void _otherServerTests() {
  group('another server at the address', () {
    test('a paused preview is closed, and Resume reads nothing with the old '
        'address; a check that only failed closes nothing', () async {
      final preview = PreviewHarness();
      await preview.startPlaying(
        () => unawaited(preview.player.play(const LibraryTrackPreview('t1'))),
      );
      await preview.player.pause();

      preview.gate.announce(const BindingUnverified('no answer'));
      await preview.container.pump();
      expect(preview.playerState.status, PreviewStatus.paused);

      preview.gate.announce(
        const BindingDifferentServer(
          boundInstanceId: 'a',
          serverInstanceId: 'b',
        ),
      );
      await preview.until(PreviewStatus.idle);
      expect(preview.playerState.source, isNull);
      expect(preview.engine.disposed, isTrue);

      await preview.player.resume();
      expect(preview.engines.expand((e) => e.loads), hasLength(1));
    });
  });
}
