import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/player/player.dart';
import 'package:frontend/features/queue/queue.dart';
import 'package:frontend/ui/design/display.dart';
import 'package:frontend/ui/design/marquee.dart';

import '../../../helpers/app_fonts.dart';
import '../../../ui/design/page_stage.dart' show compactWindow, wideWindow;
import 'player_page_stage.dart';
import 'player_stage.dart';

/// The title and the artist of the page, which scroll where they are too long.
void main() {
  setUpAll(loadAppFonts);

  _scrollingTests();
  _cutTests();
  _fittingTests();
}

/// Too long for the line under the title of a wide page too.
const _longerArtist = '$longArtist with the Chamber Choir of the Western Isles';

/// The marquees of the page that are not a row of the queue.
List<Marquee> _ofTheHead(WidgetTester tester) => tester
    .widgetList<Marquee>(
      find.byElementPredicate((element) {
        if (element.widget is! Marquee) return false;
        var isInQueue = false;
        element.visitAncestorElements((above) {
          isInQueue = above.widget is QueueSection;
          return !isInQueue;
        });
        return !isInQueue;
      }),
    )
    .toList();

/// Each print of the title: two while it scrolls.
Iterable<String> _titlePrints(WidgetTester tester) => tester
    .widgetList<Display>(
      find.descendant(
        of: find.byType(PlayerPage),
        matching: find.byType(Display),
      ),
    )
    .map((display) => display.text);

Future<PlayerPageStage> _show(
  WidgetTester tester,
  Size window, {
  required bool motion,
  String title = longTitle,
  String artist = _longerArtist,
}) async {
  final stage = PlayerPageStage(
    tester,
    playerWith(title: title, artist: artist),
  );
  await stage.show(window: window, motion: motion);
  await tester.pump();
  return stage;
}

const _compactLine = '$_longerArtist  ·  Salt and Signal';

void _scrollingTests() {
  group('scrolling', () {
    for (final (window, below) in [
      (compactWindow, _compactLine),
      (wideWindow, _longerArtist),
    ]) {
      testWidgets(
        'at ${window.width.round()} px a long title and the line under '
        'it scroll, and nothing else of the head does',
        (tester) async {
          await _show(tester, window, motion: true);

          final marquees = _ofTheHead(tester);
          expect(
            [for (final marquee in marquees) marquee.lines.single.text],
            [longTitle.toUpperCase(), below],
          );
          expect(_titlePrints(tester), [
            longTitle.toUpperCase(),
            longTitle.toUpperCase(),
          ]);
          expect(find.bySemanticsLabel(longTitle), findsOneWidget);
        },
      );
    }
  });
}

void _cutTests() {
  group('cut', () {
    for (final window in [compactWindow, wideWindow]) {
      testWidgets('at ${window.width.round()} px under reduce motion both are '
          "cut with '…' on one line", (tester) async {
        await _show(tester, window, motion: false);

        final title = _titlePrints(tester).single;
        expect(title, endsWith('…'));
        expect(
          longTitle.toUpperCase(),
          startsWith(title.substring(0, title.length - 1)),
        );
        expect(
          find.textContaining(RegExp(r'^The Philharmonic.*…$')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      });
    }
  });
}

void _fittingTests() {
  group('fitting', () {
    testWidgets('a title and a line that fit stand whole in the middle of a '
        'phone, and a long one begins at its left', (tester) async {
      await _show(
        tester,
        compactWindow,
        motion: true,
        title: 'Night Drive',
        artist: 'Mira Velde',
      );
      expect(_titlePrints(tester), ['NIGHT DRIVE']);
      final marquees = find.byType(Marquee);
      for (var line = 0; line < 2; line++) {
        expect(tester.getCenter(marquees.at(line)).dx, closeTo(195, 0.6));
      }

      await _show(tester, compactWindow, motion: true);
      expect(tester.getTopLeft(marquees.first).dx, closeTo(18, 0.1));
      expect(tester.getSize(marquees.first).width, closeTo(354, 0.1));
    });
  });
}
