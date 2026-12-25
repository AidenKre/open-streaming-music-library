// The two forms of the chart: columns, and a row for each bar.
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/stats/stats_viewmodel.dart';
import 'package:frontend/features/stats/view/chart_bar.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/typed_parts.dart';
import '../../../ui/design/print_piece.dart';
import 'stats_page_stage.dart';
import 'stats_samples.dart';

void main() {
  setUpAll(loadAppFonts);

  _columnTests();
  _dayAxisTests();
  _rowTests();
  _aheadTests();
  _formTests();
  _emptyChartTests();
  _roomTests();
  _spokenTests();
  _barTests();
}

const _windows = [compactWindow, wideWindow];

/// The hours of a day with listens at 7, 12 and 13 o'clock.
final _day = StatsChart(
  title: 'Minutes per hour',
  scale: const ['0', '20', '40'],
  bars: [
    for (var hour = 0; hour < 24; hour++)
      StatsBar(
        label: hoursOfDay[hour],
        spokenLabel: hour < 12 ? 'hour $hour AM' : 'hour $hour PM',
        number: switch (hour) {
          7 => '10',
          13 => '28',
          _ => '0',
        },
        share: switch (hour) {
          7 => 0.25,
          13 => 0.7,
          _ => 0,
        },
        isListed: const [0, 7, 12, 13].contains(hour),
      ),
  ],
  calendar: null,
);

Future<void> _show(
  WidgetTester tester,
  StatsChart chart, {
  Size window = compactWindow,
}) => showStats(tester, statsState(numbers: numbersOf(chart)), window: window);

void _columnTests() {
  for (final window in _windows) {
    testWidgets('columns are as high as their share, each with its '
        'number above and its time below, ${window.width} wide', (
      tester,
    ) async {
      await _show(tester, threeDays, window: window);
      final [monday, tuesday, wednesday] = barsOnPage(tester);
      final [top] = linesReading(tester, '100');
      final [half] = linesReading(tester, '50');
      final base = monday.rect.bottom;
      final plot = monday.rect.height / 0.64;
      expect(wednesday.rect.height, closeTo(plot * 0.32, 0.1));
      expect(wednesday.rect.bottom, closeTo(base, 0.1));
      expect(top.center.dy, closeTo(base - plot, 3));
      expect(half.center.dy, closeTo(base - plot / 2, 3));
      expect(top.right, lessThan(monday.rect.left));

      for (final (number, day, bar) in [
        ('64', 'Mon', monday.rect),
        ('32', 'Wed', wednesday.rect),
      ]) {
        final [above] = linesReading(tester, number);
        final [below] = linesReading(tester, day);
        expect(above.center.dx, closeTo(bar.center.dx, 1));
        expect(above.bottom, inInclusiveRange(bar.top - 8, bar.top));
        expect(below.center.dx, closeTo(bar.center.dx, 1));
        expect(below.top, greaterThan(base));
      }

      expect((monday.isEmpty, tuesday.isEmpty), (false, true));
      expect(tuesday.rect.height, 2);
      expect(tuesday.rect.width, closeTo(monday.rect.width, 0.1));
      // The only 0 is that of the scale.
      expect(linesReading(tester, '0'), hasLength(1));
      expect(linesReading(tester, 'Tue'), hasLength(1));
    });
  }

  testWidgets('a very short time still shows as a bar', (tester) async {
    await _show(
      tester,
      chartOf([statsBar('Mon', '100', 1), statsBar('Tue', '0', 0.001)]),
    );
    final [_, short] = barsOnPage(tester);
    expect((short.isEmpty, short.rect.height), (false, 3));
    expect(linesReading(tester, '0'), hasLength(2));

    await _show(
      tester,
      chartOf([
        for (var month = 1; month <= 11; month++) statsBar('M$month', '100', 1),
        statsBar('M12', '0', 0.001),
      ]),
    );
    final row = barsOnPage(tester).last;
    expect((row.isEmpty, row.rect.width), (false, 3));
  });
}

void _dayAxisTests() {
  testWidgets('a wide page has a column for all 24 hours and names every '
      'third', (tester) async {
    await _show(tester, _day, window: wideWindow);
    final bars = barsOnPage(tester);
    expect(bars, hasLength(24));
    // So many stand close together.
    expect(bars[1].rect.left - bars[0].rect.right, closeTo(5, 0.1));
    final words = wordsOnPage(tester);
    expect(words.where(RegExp(r'^(\d+:00|12 [AP]M)$').hasMatch), [
      '12 AM',
      '3:00',
      '6:00',
      '9:00',
      '12 PM',
      '3:00',
      '6:00',
      '9:00',
    ]);
    expect(words, containsAll(['10', '28']));
  });
}

void _rowTests() {
  testWidgets('a phone has a row for each listed hour, its number in a column '
      'at the right and the scale below', (tester) async {
    await _show(tester, _day);
    final bars = barsOnPage(tester);
    final [midnight, seven, noon, one] = bars;
    expect([for (final bar in bars) bar.isEmpty], [true, false, true, false]);
    expect(one.rect.width, closeTo(seven.rect.width * 2.8, 0.1));
    expect(midnight.rect.width, 2);
    final starts = {for (final bar in bars) bar.rect.left};
    expect(starts, hasLength(1));

    final zeros = linesReading(tester, '0');
    for (final (label, number, bar) in [
      ('12 AM', zeros[0], midnight.rect),
      ('7:00', linesReading(tester, '10').single, seven.rect),
      ('12 PM', zeros[1], noon.rect),
      ('1:00', linesReading(tester, '28').single, one.rect),
    ]) {
      final [name] = linesReading(tester, label);
      expect(name.right, lessThan(bar.left));
      expect(name.center.dy, closeTo(bar.center.dy, 1.5));
      expect(number.right, closeTo(compactWindow.width - 18, 1));
      expect(number.center.dy, closeTo(bar.center.dy, 1.5));
      expect(number.left, greaterThan(bar.right));
    }

    final room = one.rect.width / 0.7;
    final [half] = linesReading(tester, '20');
    final [top] = linesReading(tester, '40');
    expect(zeros[2].center.dx, closeTo(starts.single, 1));
    expect(half.center.dx, closeTo(starts.single + room / 2, 1));
    expect(top.center.dx, closeTo(starts.single + room, 1));
    expect(top.top, greaterThan(one.rect.bottom));
  });
}

void _aheadTests() {
  testWidgets('a month that has not begun has a row without a number', (
    tester,
  ) async {
    await _show(
      tester,
      chartOf([
        for (var month = 1; month <= 11; month++)
          statsBar('M$month', '${month + 60}', month / 20),
        statsBar('Dec', null, 0),
      ]),
    );
    expect(barsOnPage(tester), hasLength(12));
    final [december] = linesReading(tester, 'Dec');
    expect([
      for (final line in linesOf(tester, find.byType(ChartBar).last)) line.text,
    ], isEmpty);
    expect(
      [
        for (final line in linesOf(tester, find.byType(WidgetsApp)))
          if ((line.rect.center.dy - december.center.dy).abs() < 5) line.text,
      ],
      ['Dec'],
    );
  });
}

/// Whether the bars of the chart grow to the right.
bool _isInRows(WidgetTester tester) {
  final bars = barsOnPage(tester);
  return bars.first.rect.left == bars.last.rect.left;
}

StatsChart _years(int count, {String number = '9.5'}) => chartOf(
  [
    for (var year = 0; year < count; year++)
      statsBar('${2027 - count + year}', number, 0.95),
  ],
  title: 'Days per year',
  scale: const ['0', '5.0', '10.0'],
);

void _formTests() {
  testWidgets('a phone has columns for up to seven bars and rows for more, and '
      'a wide page has columns', (tester) async {
    for (final (count, window, inRows) in [
      (7, compactWindow, false),
      (8, compactWindow, true),
      (12, wideWindow, false),
    ]) {
      await _show(tester, _years(count), window: window);
      expect(barsOnPage(tester), hasLength(count));
      expect(_isInRows(tester), inRows, reason: '$count bars, $window');
    }
  });

  testWidgets('columns too narrow for their numbers become rows', (
    tester,
  ) async {
    await _show(tester, _years(7, number: '1234.5'));
    expect(_isInRows(tester), isTrue);
    await _show(tester, _years(40, number: '104.5'), window: wideWindow);
    expect(_isInRows(tester), isTrue);
  });
}

void _emptyChartTests() {
  for (final window in _windows) {
    testWidgets('a period without a listen has only thin lines and no scale, '
        '${window.width} wide', (tester) async {
      await _show(
        tester,
        chartOf([
          for (final day in ['Mon', 'Tue', 'Wed']) statsBar(day, '0', 0),
        ], scale: const []),
        window: window,
      );
      expect(
        [for (final bar in barsOnPage(tester)) bar.isEmpty],
        [true, true, true],
      );
      expect(linesReading(tester, '0'), isEmpty);
      expect(wordsOnPage(tester), containsAll(['Mon', 'Tue', 'Wed']));
    });
  }
}

void _roomTests() {
  testWidgets('the longest scale has room at the left edge, also with large '
      'text', (tester) async {
    setTextScale(tester, 1.3);
    await _show(
      tester,
      chartOf(
        [statsBar('2026', '364.9', 0.92)],
        title: 'Days per year',
        scale: const ['0', '200.0', '400.0'],
      ),
    );
    final [top] = linesReading(tester, '400.0');
    expect(top.left, greaterThanOrEqualTo(0));
    expect(top.right, lessThan(barsOnPage(tester).single.rect.left));
  });
}

void _spokenTests() {
  for (final (name, chart, window) in [
    ('columns', threeDays, wideWindow),
    ('rows', _day, compactWindow),
  ]) {
    testWidgets('a screen reader hears each time of the $name with its '
        'number', (tester) async {
      await _show(tester, chart, window: window);
      final (label, number) = name == 'rows'
          ? ('hour 7 AM', '10')
          : ('Tue', '0');
      expect(tester.getSemantics(find.bySemanticsLabel(label)).value, number);
      // The scale is only to look at.
      expect(
        find.bySemanticsLabel(name == 'rows' ? '40' : '100'),
        findsNothing,
      );
      expect(
        tester.getSemantics(find.bySemanticsLabel(chart.title)),
        isSemantics(isHeader: true),
      );
    });
  }
}

void _barTests() {
  testWidgets('a bar is in the first ink on a second print, and one without a '
      'listen is dim with none', (tester) async {
    Future<Painting> paint({required bool isEmpty}) async {
      await pumpPiece(
        tester,
        SizedBox(
          width: 40,
          height: 30,
          child: ChartBar(isEmpty: isEmpty, slip: const Offset(4, 3), seed: 3),
        ),
        tokens: plainInks,
      );
      return paintingOf(tester);
    }

    final full = await paint(isEmpty: false);
    final blue = full.boundsOf(blueInk)!;
    expect(blue.width, closeTo(40, 2));
    expect(blue.height, closeTo(30, 2));
    final red = full.boundsOf(redInk)!;
    expect(red.right, inInclusiveRange(41, 44));
    expect(red.bottom, inInclusiveRange(31, 33));

    final empty = await paint(isEmpty: true);
    expect(empty.boundsOf(blueInk), isNull);
    expect(empty.boundsOf(redInk), isNull);
    // White at 55%.
    expect(
      empty.colorAt(const Offset(20, 15)).r * 255,
      inInclusiveRange(120, 160),
    );
  });
}
