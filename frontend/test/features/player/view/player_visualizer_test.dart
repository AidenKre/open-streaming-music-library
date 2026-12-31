import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/player/player.dart';
import 'package:frontend/features/player/view/player_visualizer.dart';
import 'package:frontend/services/settings_service.dart';

import '../../../helpers/app_fonts.dart';
import '../../../ui/design/motion_stage.dart' show expectNoMoreFrames;
import '../../../ui/design/page_stage.dart' show compactWindow, wideWindow;
import 'player_page_stage.dart';
import 'visualizer_stage.dart';

/// The visualizer over the real view models, with made-up levels.
void main() {
  setUpAll(loadAppFonts);

  _switchedOffTests();
  _pageTests();
  _pauseTests();
  _newSoundTests();
  _offScreenTests();
}

const _aSecond = Duration(seconds: 1);

/// Above this line of the compact picture, 62 pixels high, nothing is drawn
/// while the ground lies flat: its farthest line is at about 25.
const _flatFrom = 19.0;

void _switchedOffTests() {
  group('switched off', () {
    for (final setting in [Setting.batterySaver, Setting.reduceMotion]) {
      testWidgets(
        'with ${setting.name} on the page has no picture and asks for '
        'no levels',
        (tester) async {
          final stage = VisualizerStage(
            tester,
            settings: const AppSettings().withValue(setting, true),
          );
          await stage.show(const PlayerPage());

          expect(tester.getSize(find.byType(PlayerVisualizer)).height, 0);
          expect(stage.source.calls, isEmpty);
        },
      );
    }

    testWidgets(
      'switching it off while it plays stops the source and takes the '
      'picture away',
      (tester) async {
        final stage = VisualizerStage(tester);
        await stage.showAlone();
        await stage.send(1);
        expect(stage.source.calls, ['follow 1 at 108 s']);

        stage.harness.motion = motionBy(
          const AppSettings().withValue(Setting.batterySaver, true),
        );
        await stage.settle();

        expect(stage.source.calls.last, 'stop');
        expect(tester.getSize(find.byType(PlayerVisualizer)).height, 0);
        await expectNoMoreFrames(tester);
      },
    );
  });
}

void _pageTests() {
  group('on the page', () {
    for (final (window, height) in [
      (compactWindow, 64.0),
      (wideWindow, 162.0),
    ]) {
      testWidgets(
        'at ${window.width.round()} px the ground lies flat while the '
        'levels are unknown, and nothing else moves when they come',
        (tester) async {
          final stage = VisualizerStage(tester);
          await stage.show(const PlayerPage(), window: window);
          List<Rect> others() => [
            for (final text in ['1:48', '4:12', 'shuffle off', 'QUEUE'])
              tester.getRect(find.text(text)),
          ];
          expect(tester.getSize(find.byType(PlayerVisualizer)).height, height);
          expect(stage.source.calls, ['follow 1 at 108 s']);
          final flatTop = await stage.highestMark();
          final before = others();

          await stage.send(1);

          expect(await stage.highestMark(), lessThan(flatTop - 8));
          expect(others(), before);
        },
      );
    }
  });
}

void _pauseTests() {
  group('paused and playing', () {
    testWidgets('a pause holds the picture and draws no frames', (
      tester,
    ) async {
      final stage = VisualizerStage(tester);
      await stage.showAlone();
      await stage.send(1);
      expect(await stage.paintsDuring(_aSecond), greaterThan(0));
      final playing = await stage.picture();

      await stage.report(heard(playing: false));

      expect(stage.source.calls.last, 'pause');
      expect(await stage.picture(), playing);
      await expectNoMoreFrames(tester);
      expect(await stage.paintsDuring(_aSecond), 0);
    });

    testWidgets('while it plays the picture follows the position', (
      tester,
    ) async {
      final stage = VisualizerStage(tester);
      await stage.showAlone();
      await stage.send(1, at: startsAt + _aSecond);
      final before = await stage.picture();

      stage.engine.emitPosition(startsAt + const Duration(milliseconds: 500));
      await stage.settle();

      expect(await stage.picture(), isNot(before));
    });

    testWidgets('while the levels are unknown it draws no frames', (
      tester,
    ) async {
      final stage = VisualizerStage(tester);
      await stage.showAlone();

      expect(stage.source.calls, ['follow 1 at 108 s']);
      await expectNoMoreFrames(tester);
    });
  });
}

void _newSoundTests() {
  group('another sound', () {
    testWidgets('a new track never shows the levels of the one before', (
      tester,
    ) async {
      final stage = VisualizerStage(tester);
      await stage.showAlone();
      await stage.send(1);
      expect(await stage.highestMark(), lessThan(_flatFrom));

      // The queue is there before the engine is.
      await stage.report(heard(itemId: 2));
      expect(await stage.highestMark(), greaterThan(_flatFrom));

      stage.engine.emitPlayingSound(soundOf(2, itemId: 2), position: startsAt);
      await stage.send(1);
      expect(await stage.highestMark(), greaterThan(_flatFrom));
    });

    testWidgets('a seek during a pause lays the ground flat', (tester) async {
      final stage = VisualizerStage(tester);
      await stage.showAlone();
      await stage.send(1);
      await stage.report(heard(playing: false));
      expect(await stage.highestMark(), lessThan(_flatFrom));

      stage.engine.emitPlayingSound(soundOf(2), position: Duration.zero);
      await stage.settle();

      expect(await stage.highestMark(), greaterThan(_flatFrom));
    });

    testWidgets('a seek shows the levels of the new position', (tester) async {
      final stage = VisualizerStage(tester);
      await stage.showAlone();
      await stage.send(1);
      const sought = Duration(minutes: 3);

      stage.engine.emitPlayingSound(soundOf(2), position: sought);
      await stage.settle();
      expect(await stage.highestMark(), greaterThan(_flatFrom));

      await stage.send(2, at: sought);
      expect(await stage.highestMark(), lessThan(_flatFrom));
    });
  });
}

void _offScreenTests() {
  group('out of sight', () {
    testWidgets(
      'scrolled out of sight it asks for no levels and draws no frames, '
      'and follows again when it comes back',
      (tester) async {
        final stage = VisualizerStage(tester);
        await stage.show(const PlayerPage());
        await stage.send(1);

        await scrollPlayerTo(tester, 500);
        await stage.settle();
        expect(stage.source.calls.last, 'stop');
        expect(await stage.paintsDuring(_aSecond), 0);

        await scrollPlayerTo(tester, 0);
        await stage.settle();
        expect(stage.source.calls.last, 'follow 1 at 108 s');
      },
    );

    testWidgets('a window grown tall enough to show it makes it follow', (
      tester,
    ) async {
      final stage = VisualizerStage(tester);
      await stage.show(const PlayerPage(), window: const Size(390, 300));
      expect(stage.source.calls, isEmpty);

      tester.view.physicalSize = compactWindow;
      await stage.settle();

      expect(stage.source.calls, ['follow 1 at 108 s']);
    });

    testWidgets(
      'scrolled away and back during a pause the picture is the same',
      (tester) async {
        final stage = VisualizerStage(tester);
        await stage.show(const PlayerPage());
        await stage.send(1);
        await stage.report(heard(playing: false));
        final held = await stage.picture();

        await scrollPlayerTo(tester, 500);
        await stage.settle();
        await scrollPlayerTo(tester, 0);
        await stage.settle();

        expect(await stage.picture(), held);
      },
    );

    testWidgets(
      'on a page whose tickers are off it asks for no levels and draws '
      'no frames',
      (tester) async {
        final stage = VisualizerStage(tester);
        await stage.showAlone();
        await stage.send(1);

        stage.ticking.value = false;
        await stage.settle();

        expect(stage.source.calls.last, 'stop');
        await expectNoMoreFrames(tester);
      },
    );
  });
}
