import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/playback/audio_state.dart';
import 'package:frontend/ui/common/cover.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/cover_plates.dart';
import 'package:frontend/ui/design/display.dart';
import 'package:frontend/ui/design/printed_line.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/painted_parts.dart';
import '../../../helpers/pump_app.dart';
import '../../../ui/design/motion_stage.dart' show expectNoMoreFrames, runFor;
import '../player_harness.dart';
import 'now_playing_stage.dart';
import 'player_stage.dart';

/// What of the section moves, and what is painted again for it.
void main() {
  setUpAll(loadAppFonts);

  _motionTests();
  _paintTests();
}

/// The place of the plates in their loop and that of the second print of the
/// title.
(double?, TitleSlip) _moments(WidgetTester tester) => (
  tester.widget<CoverPlates>(find.byType(CoverPlates)).phase,
  tester.widget<Display>(find.byType(Display)).slip,
);

/// The section, where things may move or not.
Widget _app({required bool motion}) => ProviderScope(
  overrides: playerOverrides(playerWith()),
  child: playerApp(const NowPlayingPlace(), motion: motion),
);

void _motionTests() {
  for (final size in [phoneWindow, desktopWindow]) {
    testWidgets('at ${size.width.round()} px the plates and the title move '
        'where motion is allowed, and stand still as soon as it is not', (
      tester,
    ) async {
      tester.view
        ..physicalSize = size
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(_app(motion: true));
      expect(_moments(tester), (0, TitleSlip.none));
      await runFor(tester, const Duration(milliseconds: 2510));
      final (phase, slip) = _moments(tester);
      expect(phase, closeTo(0.25, 0.01));
      expect(slip, TitleSlip.right);

      // Within a step of both, neither is built again.
      final plates = tester.widget(find.byType(CoverPlates));
      final title = tester.widget(find.byType(Display));
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.widget(find.byType(CoverPlates)), same(plates));
      expect(tester.widget(find.byType(Display)), same(title));

      // The loop comes round after 10 seconds.
      await tester.pump(const Duration(seconds: 10));
      expect(_moments(tester).$1, closeTo(0.25, 0.01));

      await tester.pumpWidget(_app(motion: false));
      await tester.pump();
      expect(_moments(tester), (null, TitleSlip.none));
      await tester.pump(const Duration(milliseconds: 2510));
      expect(_moments(tester), (null, TitleSlip.none));
      await expectNoMoreFrames(tester);
    });
  }
}

AudioState _playingAt(int seconds) => playingAt(
  Duration(seconds: seconds),
  track: playerTrack(
    'first',
    title: 'Night Drive',
    artist: 'Mira Velde',
    length: sampleLength,
  ),
);

void _paintTests() {
  for (final size in [phoneWindow, desktopWindow]) {
    testWidgets('at ${size.width.round()} px the plates move without the cover '
        'being painted again, and the position without the plates, the title '
        'or a button', (tester) async {
      final harness = PlayerHarness(playing: _playingAt(108));
      await pumpApp(
        tester,
        const NowPlayingPlace(),
        surface: size,
        wrap: (place, _) => UncontrolledProviderScope(
          container: harness.container,
          child: playerApp(place, motion: true),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      Future<void> expectPaints(
        Future<void> Function() change, {
        required Type some,
        required List<Type> none,
      }) async {
        final painted = await partsPaintedDuring(change, holdersToo: true);
        bool isPainted(Type part) {
          final roots = tester.renderObjectList(find.byType(part)).toList();
          expect(roots, isNotEmpty, reason: '$part');
          return painted.any((one) => roots.any((root) => isWithin(one, root)));
        }

        expect(isPainted(some), isTrue, reason: '$some');
        for (final part in none) {
          expect(isPainted(part), isFalse, reason: '$part');
        }
      }

      await expectPaints(
        () => tester.pump(const Duration(milliseconds: 100)),
        some: CoverPlates,
        none: [Cover, Button],
      );
      await expectPaints(
        () {
          harness.player.report(_playingAt(109));
          return tester.pump();
        },
        some: PrintedLine,
        none: [Cover, CoverPlates, Display, Button],
      );
      expect([
        for (final line in nowPlayingLines(tester)) line.text,
      ], contains('NOW PLAYING  ·  1:49 OF 4:12'));
      await teardownTree(tester);
    });
  }
}
