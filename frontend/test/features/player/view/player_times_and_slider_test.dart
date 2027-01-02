import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/player/player_viewmodel.dart';
import 'package:frontend/features/player/view/player_times_and_slider.dart';
import 'package:frontend/playback/audio_state.dart';
import 'package:frontend/playback/playback_engine.dart';
import 'package:frontend/ui/design/slider.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/pump_app.dart';
import '../player_harness.dart';
import 'player_stage.dart';

/// The times over the slider, over the real view models.
void main() {
  setUpAll(loadAppFonts);

  _dragTests();
  _unknownLengthTests();
  _loadingTests();
  _timesTests();
}

AudioState _playingAt(
  Duration position, {
  required Duration? length,
  bool isLoading = false,
}) => playingAt(
  position,
  track: playerTrack('night', title: 'Night Drive', length: length),
  processing: isLoading
      ? EngineProcessingState.buffering
      : EngineProcessingState.ready,
);

/// Shows the times and the slider, 400 pixels wide, at [position] of a track of
/// [length].
Future<PlayerHarness> _show(
  WidgetTester tester, {
  required Duration position,
  required Duration? length,
  bool isLoading = false,
}) async {
  final harness = PlayerHarness(
    playing: _playingAt(position, length: length, isLoading: isLoading),
  );
  await pumpApp(
    tester,
    Align(
      alignment: Alignment.topLeft,
      child: SizedBox(
        width: 400,
        child: Consumer(
          builder: (_, ref, _) {
            final player = ref.watch(playerStateProvider);
            return PlayerTimesAndSlider(
              track: player.track,
              isLoading: player.loading,
            );
          },
        ),
      ),
    ),
    surface: const Size(400, 300),
    wrap: (child, _) => UncontrolledProviderScope(
      container: harness.container,
      child: playerApp(child),
    ),
  );
  return harness;
}

/// The two times, from the left.
List<String?> _times(WidgetTester tester) {
  final texts = find.descendant(
    of: find.byType(PlayerTimesAndSlider),
    matching: find.byType(Text),
  );
  return [for (final text in tester.widgetList<Text>(texts)) text.data];
}

double? _valueOf(WidgetTester tester) =>
    tester.widget<Slider>(find.byType(Slider)).value;

Offset _at(WidgetTester tester, double part) {
  final line = tester.getRect(find.byType(Slider));
  return Offset(line.left + line.width * part, line.center.dy);
}

/// Drags from a quarter of the line to its middle.
Future<TestGesture> _dragToMiddle(WidgetTester tester) async {
  final finger = await tester.startGesture(_at(tester, 0.25));
  for (final part in [0.35, 0.45, 0.5]) {
    await finger.moveTo(_at(tester, part));
    await tester.pump();
  }
  return finger;
}

void _dragTests() {
  testWidgets('a drag sends one seek when it ends, and the time stays there '
      'until the player has come to it', (tester) async {
    const length = Duration(minutes: 4);
    final harness = await _show(
      tester,
      position: const Duration(minutes: 1),
      length: length,
    );
    expect(_times(tester), ['1:00', '4:00']);

    final finger = await _dragToMiddle(tester);
    expect(_times(tester).first, '2:00');
    expect(harness.player.calls, isEmpty);
    await finger.up();
    await tester.pump();
    expect(harness.player.calls, ['seek 120000']);

    for (final (reported, shown) in [(61, '2:00'), (121, '2:01')]) {
      harness.player.report(
        _playingAt(Duration(seconds: reported), length: length),
      );
      await tester.pump();
      expect(_times(tester).first, shown, reason: 'at $reported s');
    }
    expect(harness.player.calls, hasLength(1));
  });
}

void _unknownLengthTests() {
  for (final length in [null, Duration.zero]) {
    testWidgets('with a length of $length the slider is off and the time '
        "reads '--:--', and the position runs on", (tester) async {
      final harness = await _show(
        tester,
        position: const Duration(seconds: 30),
        length: length,
      );
      expect(_times(tester), ['0:30', '--:--']);
      expect(_valueOf(tester), isNull);

      final finger = await _dragToMiddle(tester);
      await finger.up();
      harness.player.report(
        _playingAt(const Duration(seconds: 31), length: length),
      );
      await tester.pump();
      expect(harness.player.calls, isEmpty);
      expect(_times(tester), ['0:31', '--:--']);
    });
  }
}

void _loadingTests() {
  testWidgets('while the track loads the slider shows no position, and both '
      'times stay', (tester) async {
    final harness = await _show(
      tester,
      position: samplePosition,
      length: sampleLength,
      isLoading: true,
    );
    expect(_valueOf(tester), isNull);
    expect(_times(tester), ['1:48', '4:12']);

    harness.player.report(_playingAt(samplePosition, length: sampleLength));
    await tester.pump();
    expect(_valueOf(tester), closeTo(108 / 252, 0.001));
  });
}

void _timesTests() {
  testWidgets('from an hour on both times have the hours', (tester) async {
    for (final (position, length, times) in const [
      (
        Duration(hours: 1, minutes: 1, seconds: 5),
        Duration(hours: 1, minutes: 30),
        ['1:01:05', '1:30:00'],
      ),
      (
        Duration(minutes: 5, seconds: 7),
        Duration(minutes: 59, seconds: 59),
        ['5:07', '59:59'],
      ),
    ]) {
      await _show(tester, position: position, length: length);
      expect(_times(tester), times);
      await teardownTree(tester);
    }
  });
}
