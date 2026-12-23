import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/common/playing_bars.dart';
import 'package:frontend/ui/common/track_row.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/mouse.dart';
import '../../helpers/pressables.dart' show pressKey;
import '../design/motion_stage.dart' show expectNoMoreFrames, runFor;
import '../design/print_piece.dart';
import 'track_row_stage.dart';

const _long = 'Velvet Notes (Extended Session Take, Remastered 2024)';
const _start = 'Velvet Notes';

final _row = find.byType(TrackRow);

/// By then a title that scrolls has rested and is on its way.
const _onTheWay = Duration(seconds: 5);

Future<void> _show(
  WidgetTester tester, {
  String title = _long,
  bool isPlaying = false,
  bool motion = true,
  RowScreen screen = .compact,
}) => showRow(
  tester,
  TrackRow(id: 't3', title: title, isPlaying: isPlaying, onTap: (_) {}),
  screen: screen,
  motion: motion,
);

/// How far from the left edge of the row the title begins.
double _titleLeft(WidgetTester tester) => linesOf(tester, _row)
    .where((line) => line.text.startsWith(_start))
    .map((line) => line.rect.left)
    .reduce((a, b) => a < b ? a : b);

/// Checks that the title ends with '…' and stands still.
Future<void> _expectCut(WidgetTester tester) async {
  final title = tester
      .renderObjectList<RenderParagraph>(
        find.descendant(of: _row, matching: find.byType(RichText)),
      )
      .singleWhere((part) => part.text.toPlainText().startsWith(_start));
  final endsWithDots =
      title.text.toPlainText().endsWith('…') ||
      (title.didExceedMaxLines && title.overflow == TextOverflow.ellipsis);
  expect(endsWithDots, isTrue);

  final left = _titleLeft(tester);
  await runFor(tester, _onTheWay);
  expect(_titleLeft(tester), left);
}

Future<void> _expectScrolls(WidgetTester tester) async {
  expect(typedOnRow(tester), contains(_long));
  final left = _titleLeft(tester);
  await runFor(tester, _onTheWay);
  expect(_titleLeft(tester), lessThan(left - 20));
}

void main() {
  setUpAll(loadAppFonts);

  _scrollTests();
  _stillTests();
  _barTests();
}

void _scrollTests() {
  testWidgets('a long title is cut on a row that rests, and spoken whole', (
    tester,
  ) async {
    await _show(tester);

    await _expectCut(tester);
    await expectNoMoreFrames(tester);
    expect(spokenRow(tester, _start).label, contains(_long));
  });

  testWidgets('a long title scrolls while the row is playing', (tester) async {
    await _show(tester, isPlaying: true);
    await _expectScrolls(tester);

    await _show(tester);
    await _expectCut(tester);
  });

  testWidgets('a long title scrolls while a mouse is over the row', (
    tester,
  ) async {
    await _show(tester);
    final mouse = await mouseAt(tester, rowPlace(tester).center);
    addTearDown(mouse.removePointer);
    await tester.pump();
    await _expectScrolls(tester);

    await mouse.moveTo(Offset.zero);
    await tester.pump();
    await _expectCut(tester);
  });

  testWidgets('a long title scrolls while the keyboard is on the row', (
    tester,
  ) async {
    await _show(tester);
    await pressKey(tester, LogicalKeyboardKey.tab);
    await _expectScrolls(tester);

    await dropFocus(tester);
    await _expectCut(tester);
  });
}

void _stillTests() {
  testWidgets('without motion a long title is cut on every row', (
    tester,
  ) async {
    await _show(tester, isPlaying: true, motion: false);
    await _expectCut(tester);

    await _show(tester, motion: false);
    await pressKey(tester, LogicalKeyboardKey.tab);
    final mouse = await mouseAt(tester, rowPlace(tester).center);
    addTearDown(mouse.removePointer);
    await tester.pump();
    await _expectCut(tester);
  });
}

void _barTests() {
  testWidgets('the bars of the playing row move, and stand still where no '
      'motion is allowed', (tester) async {
    Future<Uint8List> painted() async =>
        (await paintedScreen(tester)).bytesIn(rowPlace(tester));

    Future<void> showBars({required bool motion}) => _show(
      tester,
      title: _start,
      isPlaying: true,
      motion: motion,
      screen: .wide,
    );

    await showBars(motion: false);
    expect(find.byType(PlayingBars), findsOneWidget);
    await expectNoMoreFrames(tester);
    final still = await painted();
    await tester.pump(const Duration(seconds: 1));
    expect(listEquals(await painted(), still), isTrue);

    await showBars(motion: true);
    var hasMoved = false;
    for (var step = 0; step < 8; step++) {
      await tester.pump(const Duration(milliseconds: 125));
      hasMoved |= !listEquals(await painted(), still);
    }
    expect(hasMoved, isTrue);

    await showBars(motion: false);
    expect(listEquals(await painted(), still), isTrue);
  });
}
