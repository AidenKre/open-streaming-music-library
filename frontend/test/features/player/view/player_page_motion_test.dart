import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/player/player.dart';
import 'package:frontend/features/queue/queue.dart';
import 'package:frontend/playback/audio_state.dart';
import 'package:frontend/ui/common/item_cover.dart';
import 'package:frontend/ui/common/track_row.dart';
import 'package:frontend/ui/design/cover_plates.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/painted_parts.dart';
import '../../../helpers/pump_app.dart';
import '../../../ui/design/motion_stage.dart' show expectNoMoreFrames, runFor;
import '../../../ui/design/page_stage.dart' show compactWindow, wideWindow;
import '../player_harness.dart';
import 'player_page_stage.dart';
import 'player_stage.dart';

/// What of the page moves, and what is built and painted again for it.
void main() {
  setUpAll(loadAppFonts);

  _positionTests();
  _platesTests();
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

Future<PlayerHarness> _show(
  WidgetTester tester,
  Size window, {
  bool motion = false,
}) async {
  final harness = PlayerHarness(
    playing: _playingAt(108),
    overrides: factsAndQueue(tester),
  );
  await pumpApp(
    tester,
    const PlayerPage(),
    surface: window,
    wrap: (page, _) => UncontrolledProviderScope(
      container: harness.container,
      child: playerApp(page, motion: motion),
    ),
  );
  await tester.pump();
  return harness;
}

bool _isCoverOrQueue(Element element) {
  bool isIn(Element at) => at.widget is ItemCover || at.widget is QueueSection;
  var isWithinOne = isIn(element);
  element.visitAncestorElements((above) {
    isWithinOne |= isIn(above);
    return !isWithinOne;
  });
  return isWithinOne;
}

void _positionTests() {
  for (final window in [compactWindow, wideWindow]) {
    testWidgets('at ${window.width.round()} px the position moves on without '
        'the cover or the queue being built or painted again', (tester) async {
      final harness = await _show(tester, window);
      expect(find.text('1:48'), findsOneWidget);
      expect(find.byType(TrackRow), findsWidgets);

      late List<RenderObject> painted;
      final built = await widgetsBuiltDuring(() async {
        painted = await partsPaintedDuring(() {
          harness.player.report(_playingAt(109));
          return tester.pump();
        }, holdersToo: true);
      }, where: _isCoverOrQueue);
      expect(find.text('1:49'), findsOneWidget);
      expect(built, isEmpty);
      for (final part in [ItemCover, TrackRow]) {
        final roots = tester.renderObjectList(find.byType(part)).toList();
        expect(
          painted.where((one) => roots.any((root) => isWithin(one, root))),
          isEmpty,
          reason: '$part',
        );
      }
    });
  }
}

void _platesTests() {
  for (final window in [compactWindow, wideWindow]) {
    testWidgets('at ${window.width.round()} px the plates move under a cover '
        'that stays, and stand still where motion is not allowed', (
      tester,
    ) async {
      double? phase() =>
          tester.widget<CoverPlates>(find.byType(CoverPlates)).phase;

      await _show(tester, window, motion: true);
      final cover = tester.widget(find.byType(ItemCover));
      await runFor(tester, const Duration(milliseconds: 2510));
      expect(phase(), closeTo(0.25, 0.02));
      expect(tester.widget(find.byType(ItemCover)), same(cover));
      await teardownTree(tester);

      await _show(tester, window);
      await tester.pump(const Duration(milliseconds: 2510));
      expect(phase(), isNull);
      await expectNoMoreFrames(tester);
      await teardownTree(tester);
    });
  }
}
