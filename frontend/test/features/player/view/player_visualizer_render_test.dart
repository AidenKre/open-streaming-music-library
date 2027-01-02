import 'dart:math' as math;
import 'dart:ui' show Offset, Size;

import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/player/player.dart';
import 'package:frontend/features/player/player_viewmodel.dart';
import 'package:frontend/features/player/view/player_visualizer.dart';
import 'package:frontend/features/player/view/visualizer_landscape.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/sound_bands.dart';
import 'package:frontend/models/sound_levels.dart';
import 'package:frontend/ui/design/display.dart';

import '../../../helpers/app_fonts.dart';
import '../../../ui/design/approved_places.dart' show approvedFrameTimes;
import '../../../ui/design/page_stage.dart' show compactWindow, wideWindow;
import '../../../ui/shell/sample_app_frame.dart';
import '../../queue/view/sample_queue.dart' show coversOfQueue;
import 'player_page_stage.dart';
import 'player_stage.dart';

/// The page with its picture of the sound and with long names, in the frame of
/// the app, at the places of the approved pages.
void main() {
  setUpAll(loadAppFonts);

  _levelsTests();
  _flatAndOffTests();
  _marqueeTests();
}

/// Made-up music: a beat every half second, a bass, and a ridge that winds
/// through the middle and the high bands.
BandLevels _musicAt(double seconds) {
  final beat = math.exp(-((seconds % 0.5) / 0.16));
  final ridge = 6 + 3 * math.sin(seconds * 2.1);
  return BandLevels([
    for (var band = 0; band < SoundBands.count; band++)
      math.min(
        1,
        0.08 +
            (band < 2 ? 0.8 * beat : 0) +
            (band < 4 ? 0.35 : 0) +
            0.6 * math.exp(-math.pow(band - ridge, 2).toDouble()) +
            (band > 12 ? 0.45 * beat : 0.12),
      ),
  ]);
}

/// The levels of the four seconds before [position].
LevelBuffer _levelsBefore(Duration position) {
  var levels = const LevelBuffer.empty();
  for (var step = -32; step <= 0; step++) {
    final place = position + landscapeStep * step;
    levels = levels.add(
      StampedLevels(
        soundId: 1,
        place: place,
        levels: _musicAt(place.inMicroseconds / 1e6),
      ),
    );
  }
  return levels;
}

class _FixedPosition implements VisualizerCommands {
  const _FixedPosition(this._position);

  final Duration _position;

  @override
  Duration positionNow() => _position;
}

List<Override> _sound(Duration time, {bool isKnown = true}) {
  final position = samplePosition + time;
  return [
    visualizerPlayingProvider.overrideWithValue(true),
    visualizerCommandsProvider.overrideWithValue(_FixedPosition(position)),
    visualizerLevelsProvider.overrideWithBuild(
      (_, _) => isKnown ? _levelsBefore(position) : const LevelBuffer.empty(),
    ),
  ];
}

Future<void> _draw(
  WidgetTester tester, {
  required String name,
  String title = 'Night Drive',
  String artist = 'Mira Velde',
  bool runs = true,
  bool isKnown = true,
  bool motion = true,
  Duration time = Duration.zero,
  String theme = 'dark',
  required void Function(Size window) expectDrawn,
}) async {
  for (final window in const [compactWindow, wideWindow]) {
    final tab = window == compactWindow ? ShellTab.queue : ShellTab.library;
    await drawInSampleFrame(
      tester,
      const PlayerPage(),
      page: 'player',
      name: name,
      tab: tab,
      windows: [window],
      theme: theme,
      player: playerWith(
        title: title,
        artist: artist,
        coverArtId: 0,
        shuffleOn: true,
        repeatMode: .all,
        visualizerRuns: runs,
      ),
      hasBell: window == wideWindow,
      covers: coversOfQueue(samplePlayerQueue),
      motion: motion,
      time: time,
      overrides: [
        navigationProvider.overrideWithBuild(
          (_, _) => NavigationState(
            tab: tab,
            stacks: {
              tab: const [OpenPlayer()],
            },
          ),
        ),
        ...factsAndQueue(tester),
        ..._sound(time, isKnown: isKnown),
      ],
      prepare: (_) => tester.pump(),
      expectDrawn: expectDrawn,
    );
  }
}

/// Where the approved page has what stands below the picture of the sound. The
/// phone has no row of buttons yet, which would stand above the queue.
void _expectWithPicture(WidgetTester tester, Size window) => expectTextsAt(
  tester,
  window == compactWindow
      ? const {
          '1:48': Offset(22, 440),
          'shuffle on': Offset(17.8, 548),
          'QUEUE': Offset(18, 590),
        }
      : const {
          '1:48': Offset(542, 238),
          'shuffle on': Offset(704.8, 361),
          '60 Hz': Offset(582.8, 523),
          '250': Offset(735.5, 523),
          '1k': Offset(888.2, 523),
          '4k': Offset(1034.8, 523),
          '16k': Offset(1139.1, 523),
          'QUEUE': Offset(542, 569),
        },
);

void _levelsTests() {
  group('with levels', () {
    testWidgets(
      'the picture of the sound stands where the approved page has it, '
      'at each of its times',
      (tester) async {
        for (final MapEntry(key: frame, value: time)
            in approvedFrameTimes.entries) {
          await _draw(
            tester,
            name: 'visualizer_levels_$frame',
            time: time,
            expectDrawn: (window) => _expectWithPicture(tester, window),
          );
        }
      },
    );

    testWidgets('the picture in the light theme', (tester) async {
      await _draw(
        tester,
        name: 'visualizer_light',
        theme: 'light',
        expectDrawn: (window) => _expectWithPicture(tester, window),
      );
    });
  });
}

void _flatAndOffTests() {
  group('flat and off', () {
    testWidgets('with unknown levels the ground is flat in the same room', (
      tester,
    ) async {
      await _draw(
        tester,
        name: 'visualizer_flat',
        isKnown: false,
        expectDrawn: (window) => _expectWithPicture(tester, window),
      );
    });

    testWidgets('switched off the page closes up', (tester) async {
      await _draw(
        tester,
        name: 'visualizer_off',
        runs: false,
        expectDrawn: (window) {
          expect(find.text('60 Hz'), findsNothing);
          expectTextsAt(tester, {
            '1:48': window == compactWindow
                ? const Offset(22, 376)
                : const Offset(542, 238),
            'QUEUE': window == compactWindow
                ? const Offset(18, 526)
                : const Offset(542, 407),
          });
        },
      );
    });
  });
}

void _marqueeTests() {
  group('long names', () {
    testWidgets('long names scroll, at each of the approved times', (
      tester,
    ) async {
      for (final MapEntry(key: frame, value: time)
          in approvedFrameTimes.entries) {
        await _draw(
          tester,
          name: 'marquee_$frame',
          title: longTitle,
          artist: longArtist,
          time: time,
          expectDrawn: (window) => _expectWithPicture(tester, window),
        );
      }
    });

    testWidgets(
      'under reduce motion long names are cut and there is no picture',
      (tester) async {
        await _draw(
          tester,
          name: 'reduce_motion',
          title: longTitle,
          artist: longArtist,
          runs: false,
          motion: false,
          expectDrawn: (window) {
            expect(find.byType(PlayerVisualizer), findsOneWidget);
            expect(find.text('60 Hz'), findsNothing);
            final titles = tester
                .widgetList<Display>(find.byType(Display))
                .map((display) => display.text);
            expect(titles.single, endsWith('…'));
          },
        );
      },
    );
  });
}
