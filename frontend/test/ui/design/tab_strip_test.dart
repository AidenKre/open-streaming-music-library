import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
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
  _fewTabsTests();
  _countTests();
  _edgeTests();
}

void _firstFrameTests() {
  // Where each tab stands once it is the chosen one. The first three are in
  // view as the strip begins, the others end 14 pixels before its right edge.
  for (final (look, lefts) in const [
    (TabStripLook.plain, [14.0, 58.5, 112.5, 132.0, 94.0]),
    (TabStripLook.framed, [14.0, 60.2, 115.8, 134.4, 96.8]),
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
        expect(tab.right, lessThanOrEqualTo(186.5), reason: chosen);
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
    final tab = _sidesOf(tester, 'All time');
    expect(tab.left, greaterThanOrEqualTo(0));
    expect(tab.right, lessThanOrEqualTo(200));
  });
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
      expect(tester.getSize(_strip), const Size(200, 48));
      expect(typedIn(tester, _strip).toLowerCase(), 'day');
      expect(spokenNode('Day'), isSemantics(value: '1 of 1', isSelected: true));

      await show(const [], chosen: 'All time');
      expect(tester.getSize(_strip).height, 0);

      await show(_frames, chosen: 'All time');
      expect(_sidesOf(tester, 'All time').right, closeTo(186, 0.5));
    });
  }
}

void _countTests() {
  testWidgets('a tab shows and speaks its count, also none, and leaves out one '
      'that is not given', (tester) async {
    for (final (look, typed, inks) in const [
      (
        TabStripLook.plain,
        ['Artists', 'Albums (3)', 'Singles (0)', 'Tracks (4)'],
        [
          OsmlColor.textMuted,
          OsmlColor.text,
          OsmlColor.text,
          OsmlColor.textInverse,
        ],
      ),
      (
        TabStripLook.framed,
        ['ARTISTS', 'ALBUMS (3)', 'SINGLES (0)', 'TRACKS (4)'],
        [OsmlColor.text, OsmlColor.text, OsmlColor.text, OsmlColor.textInverse],
      ),
    ]) {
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
