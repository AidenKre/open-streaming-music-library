import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/album/view/beside_staying_column.dart';

import '../../../helpers/pump_app.dart';
import '../../../ui/design/page_stage.dart' show rowAt, rowHeight, pageRows;

void main() {
  _placeTests();
  _stayTests();
  _highColumnTests();
  _lengthTests();
  _pressTests();
}

const _window = Size(800, 500);

/// How much stands above the sliver, and how wide the column is.
const _above = 100.0;
const _columnWidth = 200.0;

const _columnKey = ValueKey('the column');
const _belowKey = ValueKey('what stands below');

final _column = find.byKey(_columnKey, skipOffstage: false);
final _below = find.byKey(_belowKey, skipOffstage: false);

final _presses = <String>[];

/// Shows a list in [_window] with a column [columnHeight] high beside [rows]
/// rows, and more than a window below both. The rows that are built are told to
/// [onBuild].
Future<void> _show(
  WidgetTester tester, {
  required double columnHeight,
  int rows = 60,
  double bottomPadding = 0,
  ValueChanged<int>? onBuild,
}) async {
  _presses.clear();
  await pumpApp(
    tester,
    MediaQuery(
      data: MediaQueryData(
        size: _window,
        padding: EdgeInsets.only(bottom: bottomPadding),
      ),
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: CustomScrollView(
          slivers: [
            const SliverToBoxAdapter(child: SizedBox(height: _above)),
            BesideStayingColumn(
              columnWidth: _columnWidth,
              column: GestureDetector(
                key: _columnKey,
                behavior: HitTestBehavior.opaque,
                onTap: () => _presses.add('column'),
                child: SizedBox(height: columnHeight),
              ),
              sliver: pageRows(rows, onBuild: onBuild),
            ),
            const SliverToBoxAdapter(
              child: SizedBox(key: _belowKey, height: 900),
            ),
          ],
        ),
      ),
    ),
    surface: _window,
    wrap: (list, _) => list,
  );
}

Future<void> _scrollTo(WidgetTester tester, double offset) async {
  tester
      .state<ScrollableState>(find.byType(Scrollable))
      .position
      .jumpTo(offset);
  await tester.pump();
}

double _topOf(WidgetTester tester) => tester.getTopLeft(_column).dy;

void _placeTests() {
  testWidgets('the column stands at the left in its width, and the list has '
      'the rest', (tester) async {
    await _show(tester, columnHeight: 300);

    expect(tester.getRect(_column), const Rect.fromLTWH(0, 100, 200, 300));
    expect(
      tester.getRect(rowAt(0)),
      const Rect.fromLTWH(200, 100, 600, rowHeight),
    );
  });
}

void _stayTests() {
  testWidgets('the column scrolls up to the top of the window, stays there and '
      'leaves with the end of the list', (tester) async {
    await _show(tester, columnHeight: 300);

    // The list is 3000 high, so its end is at 3100.
    for (final (offset, top) in [
      (60.0, 40.0),
      (100.0, 0.0),
      (101.0, 0.0),
      (1500.0, 0.0),
      (2800.0, 0.0),
      (2850.0, -50.0),
      (3000.0, -200.0),
      (1500.0, 0.0),
      (0.0, 100.0),
    ]) {
      await _scrollTo(tester, offset);
      expect(_topOf(tester), closeTo(top, 0.01), reason: 'at $offset');
    }
  });
}

void _highColumnTests() {
  for (final (height, padding, stays) in [
    (500.0, 0.0, true),
    (501.0, 0.0, false),
    (440.0, 60.0, true),
    (441.0, 60.0, false),
  ]) {
    testWidgets(
      'a column $height high ${stays ? 'stays' : 'scrolls with the rest'} in a '
      'window of 500 with $padding taken at its bottom',
      (tester) async {
        await _show(tester, columnHeight: height, bottomPadding: padding);

        await _scrollTo(tester, 100);
        expect(_topOf(tester), 0);
        await _scrollTo(tester, 350);
        expect(_topOf(tester), stays ? 0 : -250);
      },
    );
  }
}

void _lengthTests() {
  testWidgets('it is as long as the longer of the two', (tester) async {
    for (final (rows, columnHeight, end) in [
      (2, 300.0, 400.0),
      (8, 300.0, 500.0),
      (0, 300.0, 400.0),
    ]) {
      await _show(tester, columnHeight: columnHeight, rows: rows);
      expect(tester.getTopLeft(_below).dy, end, reason: '$rows rows');
    }
  });

  testWidgets('it builds only the rows near the window', (tester) async {
    final built = <int>{};
    await _show(tester, columnHeight: 300, rows: 2000, onBuild: built.add);
    await _scrollTo(tester, 50000);

    // The window has 10 rows, and 250 pixels are built before and after it.
    expect(built.length, lessThan(60));
    // The first row is at 100, and the window begins at 50000.
    expect(tester.getTopLeft(rowAt(998)).dy, 0);
  });
}

void _pressTests() {
  testWidgets('a press meets the column and the rows where they are shown', (
    tester,
  ) async {
    await _show(tester, columnHeight: 300);
    await _scrollTo(tester, 1100);

    await tester.tapAt(const Offset(100, 150));
    expect(_presses, ['column']);
    await tester.tapAt(const Offset(100, 400));
    expect(_presses, ['column'], reason: 'there is nothing below the column');
    // Row 20 is at the top.
    expect(rowAt(22).hitTestable(at: Alignment.center), findsOneWidget);
    expect(tester.getTopLeft(rowAt(22)).dy, 100);
  });
}
