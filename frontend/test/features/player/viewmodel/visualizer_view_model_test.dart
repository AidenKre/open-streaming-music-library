import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/player/player_viewmodel.dart';
import 'package:frontend/playback/audio_dependencies.dart';
import 'package:frontend/playback/audio_state.dart';
import 'package:frontend/playback/playing_sound.dart';
import 'package:frontend/services/capabilities.dart';
import 'package:frontend/services/sound_levels/sound_levels.dart';

import '../../../helpers/devices.dart';
import '../../../helpers/fake_playback_engine.dart';
import '../../../helpers/fake_sound_levels.dart';
import '../player_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  _visualizerTests();
}

const _position = Duration(seconds: 42);

void _visualizerTests() {
  group('the view model of the picture', () {
    test('the picture moves only while the track is heard', () async {
      final harness = PlayerHarness(playing: playingAt(_position));
      final moves = harness.container.listen(
        visualizerPlayingProvider,
        (_, _) {},
      );
      expect(moves.read(), isTrue);

      for (final (state, isHeard) in [
        (playingAt(_position, playWhenReady: false), false),
        (playingAt(_position, processing: .buffering), false),
        (playingAt(_position), true),
        (const AudioState(), false),
      ]) {
        await harness.report(state);
        expect(moves.read(), isHeard, reason: '${state.playback.status}');
      }
    });

    test(
      'its levels and its position are those of the sound that plays, and the '
      'source runs only while the levels are read',
      () async {
        final engine = FakePlaybackEngine();
        addTearDown(engine.dispose);
        final source = FakeSoundLevels();
        final harness = PlayerHarness(
          playing: playingAt(_position),
          overrides: [
            capabilitiesProvider.overrideWithValue(iPhoneDevice),
            playbackEngineProvider.overrideWithValue(engine),
            soundLevelsProvider.overrideWithValue(source),
          ],
        );
        engine.emitPlayingSound(
          PlayingSound(
            id: 5,
            itemId: 1,
            trackUuid: 'first',
            address: Uri.parse('http://server/first'),
          ),
          position: _position,
        );
        expect(source.calls, isEmpty);

        final levels = harness.container.listen(
          visualizerLevelsProvider,
          (_, _) {},
        );
        source.send(5, _position, 0.5);
        await harness.container.pump();

        expect(source.calls, ['follow 5 at 42 s']);
        expect(levels.read().at(_position)?.levels.first, 0.5);
        final commands = harness.container.read(visualizerCommandsProvider);
        expect(commands.positionNow(), _position);
        engine.emitPosition(const Duration(seconds: 43));
        expect(commands.positionNow(), const Duration(seconds: 43));

        levels.close();
        await harness.container.pump();
        expect(source.calls.last, 'stop');
      },
    );
  });
}
