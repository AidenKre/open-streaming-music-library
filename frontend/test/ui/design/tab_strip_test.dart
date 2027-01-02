import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/tab_strip.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/pressables.dart';
import '../../helpers/typed_parts.dart';
import 'choosing.dart';
import 'print_piece.dart';

final _strip = find.byType(TabStrip<String>);

const _frames = ['Day', 'Week', 'Month', 'Year', 'All time'];

/// The five time frames, which need more than the 200 pixels that the tests
/// give them. Each has its label as its value.
TabStrip<String> _timeFrames(
  TabStripLook look, {
  Key? key,
  required String chosen,
  List<String> labels = _frames,
  ValueChanged<String>? onChosen,
}) => TabStrip<String>(
  key: key,
  look: look,
  margin: 14,
  tabs: [for (final label in labels) StripTab(label, label: label)],
  chosen: chosen,
  onChosen: onChosen ?? (_) {},
);

/// Where the tab called [label] stands from the left edge of the strip.
({double left, double right}) _sidesOf(WidgetTester tester, String label) {
  final tab = tester.getRect(targetNamed(label));
  final edge = tester.getTopLeft(_strip).dx;
  return (left: tab.left - edge, right: tab.right - edge);
}

void main() {
  setUpAll(loadAppFonts);

  _firstFrameTests();
  _scrollTests();
  _movedTabsTests();
  _firstWordTests();
  _fewTabsTests();
  _widthTests();
  _ownWidthTests();
  _countTests();
  _edgeTests();
}

void _firstFrameTests() {
  // Where each tab stands once it is the chosen one. The first three are in
  // view as the strip begins, the others end at its margin on the right.
  for (final (look, lefts, end) in const [
    (TabStripLook.plain, [17.0, 61.5, 115.5, 129.0, 91.0], 183.0),
    (TabStripLook.framed, [14.0, 60.2, 115.8, 134.4, 96.8], 186.0),
  ]) {
    testWidgets('a ${look.name} strip shows the chosen tab in its first frame, '
        'and scrolls no further than that takes', (tester) async {
      for (final (index, chosen) in _frames.indexed) {
        await pumpPiece(
          tester,
          _timeFrames(look, key: UniqueKey(), chosen: chosen),
          width: 200,
          tokens: plainInks,
        );

        final tab = _sidesOf(tester, chosen);
        expect(tab.left, closeTo(lefts[index], 0.5), reason: chosen);
        expect(tab.right, lessThanOrEqualTo(end + 0.5), reason: chosen);
        // The second print of the slab, as it is painted in that frame.
        final slab = (await paintingOf(tester)).boundsOf(blueInk);
        expect(slab, isNotNull, reason: chosen);
        expect(slab!.right, closeTo(tab.right, 8), reason: chosen);
      }
    });
  }
}

void _scrollTests() {
  testWidgets('a strip scrolls to a tab that becomes the chosen one, and stays '
      'where the user leaves it while the chosen one is the same', (
    tester,
  ) async {
    Future<void> show(String chosen) async {
      await pumpPiece(tester, _timeFrames(.framed, chosen: chosen), width: 200);
      await tester.pumpAndSettle();
    }

    await show('Day');
    await show('All time');
    expect(_sidesOf(tester, 'All time').right, closeTo(186, 0.5));
    await show('Day');
    expect(_sidesOf(tester, 'Day').left, closeTo(14, 0.5));

    await tester.drag(_strip, const Offset(-90, 0));
    await tester.pumpAndSettle();
    final left = _sidesOf(tester, 'Month').left;
    expect(left, lessThan(100));
    await show('Day');
    expect(_sidesOf(tester, 'Month').left, left);
  });

  testWidgets('a tab out of view that gets the focus by an arrow key is '
      'scrolled into view', (tester) async {
    await showChooser(
      tester,
      chosen: 'Day',
      make: (chosen, onChosen) => SizedBox(
        width: 200,
        child: _timeFrames(.framed, chosen: chosen!, onChosen: onChosen),
      ),
    );

    await pressKey(tester, LogicalKeyboardKey.tab);
    for (var time = 0; time < 4; time++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
    }

    expect(focusedLabel(tester), 'All time');
    expect(_sidesOf(tester, 'All time').right, closeTo(186, 0.5));

    for (var time = 0; time < 4; time++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pumpAndSettle();
    }

    expect(focusedLabel(tester), 'Day');
    expect(_sidesOf(tester, 'Day').left, closeTo(14, 0.5));
  });
}

/// Shows the tabs of the Library in [width] pixels with Tracks chosen, the
/// second and the last one with a count where it [hasCounts].
Future<void> _showLibraryTabs(
  WidgetTester tester, {
  Key? key,
  required double width,
  bool hasCounts = false,
}) async {
  await pumpPiece(
    tester,
    TabStrip<String>(
      key: key,
      margin: 14,
      tabs: [
        const StripTab('Artists', label: 'Artists'),
        StripTab('Albums', label: 'Albums', count: hasCounts ? 3 : null),
        const StripTab('Singles', label: 'Singles'),
        StripTab('Tracks', label: 'Tracks', count: hasCounts ? 4 : null),
      ],
      chosen: 'Tracks',
      onChosen: (_) {},
    ),
    width: width,
  );
  await tester.pumpAndSettle();
}

void _movedTabsTests() {
  testWidgets('the chosen tab stays in view when counts move the tabs and when '
      'the strip becomes narrower', (tester) async {
    await _showLibraryTabs(tester, width: 390);
    expect(_sidesOf(tester, 'Tracks').right, lessThan(376));
    await _showLibraryTabs(tester, width: 390, hasCounts: true);
    expect(_sidesOf(tester, 'Tracks 4').right, closeTo(373, 0.5));

    final key = UniqueKey();
    await _showLibraryTabs(tester, key: key, width: 600);
    await _showLibraryTabs(tester, key: key, width: 250);
    expect(_sidesOf(tester, 'Tracks').right, closeTo(233, 0.5));
  });

  testWidgets('a strip that the user scrolled stays there when it is built '
      'again, and when it changes with the chosen tab out of view', (
    tester,
  ) async {
    await _showLibraryTabs(tester, width: 250);

    // The chosen tab is still in view, nearer to the edge than the margin.
    await tester.drag(_strip, const Offset(28, 0));
    await tester.pumpAndSettle();
    final right = _sidesOf(tester, 'Tracks').right;
    expect(right, inExclusiveRange(237, 250));
    await _showLibraryTabs(tester, width: 250);
    expect(_sidesOf(tester, 'Tracks').right, right);

    await tester.drag(_strip, const Offset(200, 0));
    await tester.pumpAndSettle();
    final left = _sidesOf(tester, 'Artists').left;
    expect(_sidesOf(tester, 'Tracks').left, greaterThan(250));
    await _showLibraryTabs(tester, width: 240, hasCounts: true);
    expect(_sidesOf(tester, 'Artists').left, left);
  });
}

void _firstWordTests() {
  for (final look in TabStripLook.values) {
    testWidgets(
      'the first word of a ${look.name} strip stays at its place when '
      'counts come and when the strip has too little room',
      (tester) async {
        Future<double> firstWordAt({
          required double page,
          required double width,
          int? count,
        }) async {
          await pumpPiece(
            tester,
            OsmlLayoutBuilder(
              builder: (_, _) => SizedBox(
                width: width,
                child: TabStrip<String>(
                  look: look,
                  margin: 14,
                  tabs: [
                    const StripTab('a', label: 'Artists'),
                    StripTab('b', label: 'Albums', count: count),
                    const StripTab('c', label: 'Singles'),
                    StripTab('d', label: 'Tracks', count: count),
                  ],
                  chosen: null,
                  onChosen: (_) {},
                ),
              ),
            ),
            width: page,
          );
          await tester.pumpAndSettle();
          return linesOf(tester, _strip).first.rect.left;
        }

        for (final (page, usual) in [
          (390.0, look == .framed ? 21.0 : 25.0),
          (
            1100.0,
            switch (look) {
              .plain => 27.0,
              .small => 25.0,
              .framed => 31.0,
            },
          ),
        ]) {
          for (final (width, count) in [
            (page, null),
            (page, 3),
            (200.0, null),
            (200.0, 3),
          ]) {
            expect(
              await firstWordAt(page: page, width: width, count: count),
              closeTo(usual, 1),
              reason: 'page $page, strip $width, count $count',
            );
          }
        }
      },
    );
  }
}

void _fewTabsTests() {
  for (final look in TabStripLook.values) {
    testWidgets('a ${look.name} strip is drawn with no tab, with one, and with '
        'the tabs that come later', (tester) async {
      Future<void> show(List<String> labels, {required String chosen}) async {
        await pumpPiece(
          tester,
          _timeFrames(look, labels: labels, chosen: chosen),
          width: 200,
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: '$labels');
      }

      await show(const [], chosen: 'All time');
      expect(tester.getSize(_strip).height, 0);
      expect(typedIn(tester, _strip), isEmpty);
      expect(spokenLabels(tester), isEmpty);

      await show(const ['Day'], chosen: 'Day');
      final only = _sidesOf(tester, 'Day');
      expect(
        tester.getSize(_strip).width,
        closeTo(only.right + only.left, 0.1),
      );
      expect(tester.getSize(_strip).height, 48);
      expect(typedIn(tester, _strip).toLowerCase(), 'day');
      expect(spokenNode('Day'), isSemantics(value: '1 of 1', isSelected: true));

      await show(const [], chosen: 'All time');
      expect(tester.getSize(_strip).height, 0);

      await show(_frames, chosen: 'All time');
      final end = switch (look) {
        .plain => 183,
        .small || .framed => 186,
      };
      expect(_sidesOf(tester, 'All time').right, closeTo(end, 0.5));
    });
  }
}

/// Shows [strip] in [width] pixels, on a page of [page].
Future<void> _showStripIn(
  WidgetTester tester,
  TabStrip<String> strip, {
  required double width,
  required double page,
  required double textScale,
}) => pumpPiece(
  tester,
  OsmlLayoutBuilder(
    builder: (_, _) => SizedBox(
      width: page,
      height: 48,
      child: OverflowBox(
        alignment: Alignment.topLeft,
        maxWidth: double.infinity,
        child: SizedBox(width: width, child: strip),
      ),
    ),
  ),
  width: page,
  textScale: textScale,
);

/// Checks that a [look] strip of [labels] as wide as it says it has to be does
/// not scroll, and has its tabs where they stand in a strip with room to spare.
Future<void> _expectNoScroll(
  WidgetTester tester,
  TabStripLook look,
  List<String> labels, {
  required double page,
  required double textScale,
}) async {
  final reason = '$labels at $page and $textScale';
  final strip = _timeFrames(look, labels: labels, chosen: labels.first);
  Future<List<({double left, double right})>> sidesIn(double width) async {
    await _showStripIn(
      tester,
      strip,
      width: width,
      page: page,
      textScale: textScale,
    );
    return [for (final label in labels) _sidesOf(tester, label)];
  }

  final roomy = await sidesIn(2000);
  final width = strip.widthAt(
    tester.element(targetNamed(labels.first)),
    OsmlLayout.forWidth(page),
  );
  expect(await sidesIn(width), roomy, reason: reason);
  expect(
    width - roomy.last.right,
    closeTo(roomy.first.left, 0.1),
    reason: reason,
  );
  final scroll = tester.state<ScrollableState>(
    find.descendant(of: _strip, matching: find.byType(Scrollable)),
  );
  expect(scroll.position.maxScrollExtent, 0, reason: reason);
}

void _widthTests() {
  const four = ['Artists', 'Albums', 'Singles', 'Tracks'];
  for (final look in TabStripLook.values) {
    for (final labels in [
      four,
      [...four, 'Playlists'],
    ]) {
      testWidgets('a ${look.name} strip of ${labels.length} tabs as wide as it '
          'says it has to be does not scroll', (tester) async {
        for (final (page, textScale) in const [
          (390.0, 1.0),
          (390.0, 1.3),
          (1280.0, 1.0),
          (1280.0, 1.3),
          (1280.0, 2.0),
        ]) {
          await _expectNoScroll(
            tester,
            look,
            labels,
            page: page,
            textScale: textScale,
          );
        }
      });
    }
  }
}

void _ownWidthTests() {
  for (final look in TabStripLook.values) {
    // The margin of the tabs where they fit with the usual room between their
    // words and with the tight one, and how much narrower the five time frames
    // are with the tight one. The page is a compact one.
    final (margin, tightMargin, saved) = switch (look) {
      .plain => (14.0, 17.0, 24.0),
      .small => (14.0, 14.0, 0.0),
      .framed => (14.0, 14.0, 8.0),
    };
    testWidgets('a ${look.name} strip whose tabs fit is as wide as its tabs, '
        'and one whose tabs do not fit takes the room', (tester) async {
      Future<double> widthIn(
        double room, {
        List<String> tabs = _frames,
        String chosen = 'Day',
      }) async {
        await pumpPiece(
          tester,
          _timeFrames(look, labels: tabs, chosen: chosen),
          width: room,
        );
        await tester.pumpAndSettle();
        return tester.getSize(_strip).width;
      }

      final roomy = await widthIn(700);
      expect(roomy, closeTo(_sidesOf(tester, 'All time').right + margin, 0.1));

      // Too little for the usual room between the words, where that differs.
      final less = await widthIn(roomy - saved / 2);
      expect(less, closeTo(roomy - saved, 0.1));
      expect(
        less,
        closeTo(
          _sidesOf(tester, 'All time').right +
              (saved == 0 ? margin : tightMargin),
          0.1,
        ),
      );

      expect(await widthIn(200), 200);

      // A chosen tab that was in view stays there in a narrower room.
      for (final room in const [200.0, 160.0]) {
        await widthIn(room, chosen: 'All time');
        expect(
          _sidesOf(tester, 'All time').right,
          closeTo(room - tightMargin, 0.5),
        );
      }

      expect(await widthIn(700, tabs: const []), 0);
    });
  }
}

void _countTests() {
  testWidgets('a tab shows and speaks its count, also none, and leaves out one '
      'that is not given', (tester) async {
    for (final look in TabStripLook.values) {
      final (typed, inks) = switch (look) {
        .plain => (
          ['Artists', 'Albums (3)', 'Singles (0)', 'Tracks (4)'],
          [
            OsmlColor.textMuted,
            OsmlColor.text,
            OsmlColor.text,
            OsmlColor.textInverse,
          ],
        ),
        .small => (
          ['Artists', 'Albums (3)', 'Singles (0)', 'Tracks (4)'],
          [
            OsmlColor.text,
            OsmlColor.text,
            OsmlColor.text,
            OsmlColor.textInverse,
          ],
        ),
        .framed => (
          ['ARTISTS', 'ALBUMS (3)', 'SINGLES (0)', 'TRACKS (4)'],
          [
            OsmlColor.text,
            OsmlColor.text,
            OsmlColor.text,
            OsmlColor.textInverse,
          ],
        ),
      };
      await pumpPiece(
        tester,
        TabStrip<int>(
          look: look,
          margin: 14,
          tabs: const [
            StripTab(1, label: 'Artists'),
            StripTab(2, label: 'Albums', count: 3),
            StripTab(3, label: 'Singles', count: 0),
            StripTab(4, label: 'Tracks', count: 4),
          ],
          chosen: 4,
          onChosen: (_) {},
        ),
        width: 600,
      );

      final strip = find.byType(TabStrip<int>);
      expect(
        [for (final line in linesOf(tester, strip)) line.text],
        typed,
        reason: look.name,
      );
      expect(
        [for (final style in textStylesIn(tester, strip)) style.color],
        [for (final ink in inks) OsmlTokens.dark.color(ink)],
        reason: look.name,
      );
      expect(spokenLabels(tester), [
        'Artists',
        'Albums 3',
        'Singles 0',
        'Tracks 4',
      ]);
    }
  });
}

void _edgeTests() {
  testWidgets('a strip that is scrolled cuts frames and slabs at its left and '
      'right end only', (tester) async {
    await pumpPiece(
      tester,
      SizedBox(height: 44, child: _timeFrames(.framed, chosen: 'Year')),
      width: 200,
      tokens: plainInks,
    );

    // A tab is cut at each end.
    expect(_sidesOf(tester, 'Day').left, lessThan(0));
    expect(_sidesOf(tester, 'All time').right, greaterThan(200));

    final painting = await paintingOf(tester);
    final frames = painting.boundsOf(yellowInk)!;
    expect(frames.left, inInclusiveRange(0, 13));
    expect(frames.right, inInclusiveRange(186, 200));
    expect(frames.top, lessThan(-1));
    expect(painting.boundsOf(blueInk)!.bottom, greaterThan(46));
  });
}
