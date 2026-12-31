import 'package:flutter/material.dart' show Scaffold;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/player/view/player_visualizer.dart';
import 'package:frontend/features/player/view/visualizer_landscape.dart';
import 'package:frontend/playback/audio_dependencies.dart';
import 'package:frontend/playback/audio_state.dart';
import 'package:frontend/playback/playing_sound.dart';
import 'package:frontend/services/allowed_motion.dart';
import 'package:frontend/services/capabilities.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:frontend/services/sound_levels/sound_levels.dart';

import '../../../helpers/devices.dart';
import '../../../helpers/fake_playback_engine.dart';
import '../../../helpers/fake_sound_levels.dart';
import '../../../helpers/painted_parts.dart';
import '../../../helpers/painted_pixels.dart';
import '../../../helpers/pump_app.dart';
import '../../../ui/design/motion_stage.dart' show isInk;
import '../../../ui/design/page_stage.dart' show compactWindow;
import '../player_harness.dart';
import 'player_page_stage.dart';
import 'player_stage.dart';

/// Where the sound stands when a test begins.
const startsAt = samplePosition;

/// What [settings] lets move, as the app decides it.
AllowedMotion motionBy(AppSettings settings) =>
    allowedMotionBy(AsyncData(settings), systemReducesMotion: false);

/// A track of the queue entry [itemId] that is at [position].
AudioState heard({int itemId = 1, bool playing = true}) => playingAt(
  startsAt,
  itemId: itemId,
  playWhenReady: playing,
  track: playerTrack(
    'track-$itemId',
    title: 'Night Drive',
    artist: 'Mira Velde',
    length: sampleLength,
  ),
);

PlayingSound soundOf(int id, {int itemId = 1}) => PlayingSound(
  id: id,
  itemId: itemId,
  trackUuid: 'track-$itemId',
  address: Uri.parse('http://server/tracks/track-$itemId/stream'),
);

/// The visualizer over the real view models, with a made-up player, engine and
/// source of levels. Sound 1 of the queue entry 1 plays at [startsAt].
class VisualizerStage {
  VisualizerStage(this.tester, {AppSettings settings = const AppSettings()}) {
    harness = PlayerHarness(
      playing: heard(),
      motion: motionBy(settings),
      overrides: [
        capabilitiesProvider.overrideWithValue(iPhoneDevice),
        playbackEngineProvider.overrideWithValue(engine),
        soundLevelsProvider.overrideWithValue(source),
        ...factsAndQueue(tester),
      ],
    );
    addTearDown(engine.dispose);
    engine.emitPlayingSound(soundOf(1), position: startsAt);
  }

  final WidgetTester tester;
  final engine = FakePlaybackEngine();
  final source = FakeSoundLevels();
  late final PlayerHarness harness;

  /// Whether tickers below the shown widget run.
  final ticking = ValueNotifier(true);

  Future<void> show(Widget child, {Size window = compactWindow}) async {
    await pumpApp(
      tester,
      Scaffold(
        backgroundColor: const Color(0x00000000),
        body: ValueListenableBuilder(
          valueListenable: ticking,
          builder: (_, enabled, child) =>
              TickerMode(enabled: enabled, child: child!),
          child: child,
        ),
      ),
      surface: window,
      wrap: (shown, _) => UncontrolledProviderScope(
        container: harness.container,
        child: playerApp(shown, motion: true),
      ),
    );
    await settle();
  }

  /// The visualizer alone, on a compact window.
  Future<void> showAlone() => show(
    const Align(
      alignment: Alignment.topLeft,
      child: SizedBox(width: 346, child: PlayerVisualizer(isWide: false)),
    ),
  );

  /// Draws what a change asks for: it takes a frame to find out whether the
  /// picture is on screen, and one to draw it.
  Future<void> settle() async {
    for (var frame = 0; frame < 3; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
  }

  /// The source sends [level] for every band around [at] of the sound [id].
  Future<void> send(int id, {Duration at = startsAt, double level = 1}) {
    for (var step = -32; step <= 0; step++) {
      source.send(id, at + landscapeStep * step, level);
    }
    return settle();
  }

  Finder get _visualizer => find.byType(PlayerVisualizer);

  Future<PaintedPixels> pixels() => PaintedPixels.of(tester, _visualizer);

  Future<Rect> _strip() async =>
      Offset.zero &
      tester.getSize(
        find
            .descendant(of: _visualizer, matching: find.byType(CustomPaint))
            .first,
      );

  /// The player reports [state].
  Future<void> report(AudioState state) {
    harness.player.report(state);
    return settle();
  }

  /// The bytes of the picture.
  Future<List<int>> picture() async => (await pixels()).bytesIn(await _strip());

  /// How far below the top of the picture its highest mark is: near the bottom
  /// while the ground lies flat.
  Future<double> highestMark() async => (await pixels())
      .boundsOf(await _strip(), (color) => color.a > 0 && isInk(color))!
      .top;

  /// How often the landscape is painted while [time] goes by.
  Future<int> paintsDuring(Duration time) async {
    final painted = await partsPaintedDuring(() => tester.pump(time));
    final landscape = tester.renderObject(
      find
          .descendant(of: _visualizer, matching: find.byType(RepaintBoundary))
          .first,
    );
    return painted.where((part) => isWithin(part, landscape)).length;
  }
}
