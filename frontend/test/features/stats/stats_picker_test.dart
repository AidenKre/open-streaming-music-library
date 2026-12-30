// The period picker: its cells, its pages and what a pick does.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/stats_period.dart';
import 'package:frontend/services/app_lifecycle_service.dart';

import 'stats_harness.dart';

void main() {
  _dayAndWeekTests();
  _monthTests();
  _yearTests();
  _newYearTests();
  _pickTests();
}

/// Thursday 10 September 2026, 11:30.
final _september = summer(2026, 9, 10, 11, 30);

final _listens = [
  listen(winter(2019, 2, 3)),
  listen(winter(2024, 2, 3)),
  listen(summer(2025, 6, 7)),
  listen(summer(2026, 3, 31)),
  listen(summer(2026, 8, 5)),
  listen(summer(2026, 8, 31, 23, 30)),
  listen(summer(2026, 9, 1)),
  listen(summer(2026, 9, 10, 9)),
];

Future<StatsHarness> _open(
  StatsFrame frame, {
  String locale = mondayFirst,
}) async {
  final h = await StatsHarness.create(
    _listens,
    now: _september,
    locale: locale,
  );
  await h.open(frame);
  expect(h.state.picker, isNull);
  h.commands.pressPeriod();
  return h;
}

/// The labels of the cells with listens, once they were read.
Future<List<String>> _withListens(StatsHarness h) async {
  bool holds(StatsPickerCell cell) => cell.hasListens;
  final state = await h.shows((state) => state.cells(holds).isNotEmpty);
  return state.cells(holds);
}

void _dayAndWeekTests() {
  for (final (frame, chosen) in [
    (StatsFrame.day, ['10']),
    (StatsFrame.week, ['7', '8', '9', '10', '11', '12', '13']),
  ]) {
    test('the picker of a ${frame.name} has the days of a month, those with '
        'listens and those in the future, also after previous', () async {
      final h = await _open(frame);
      expect(await _withListens(h), ['1', '10']);
      final picker = h.state.picker!;
      expect(picker.title, 'September 2026');
      expect(picker.weekdays.first, 'Mon');
      expect(picker.cells, hasLength(42));
      expect(picker.cells.first.date, DateTime.utc(2026, 8, 31));
      expect(h.state.cells((cell) => cell.isChosen), chosen);
      expect(h.state.cells((cell) => !cell.isInFuture).last, '10');
      expect(h.state.cells((cell) => cell.isInFuture), hasLength(42 - 11));
      expect(h.state.cells((cell) => !cell.isOutside), [
        for (var day = 1; day <= 30; day++) '$day',
      ]);
      expect(picker.canGoNext, isFalse);
      h.commands.pressPickerNext();
      expect(h.state.picker!.title, 'September 2026');

      h.commands.pressPickerPrevious();
      expect(h.state.picker!.title, 'August 2026');
      // Not those of September, before the ones of August are read.
      expect(h.state.cells((cell) => cell.hasListens), isEmpty);
      expect(await _withListens(h), ['5', '31']);
      expect(h.state.picker!.cells.first.date, DateTime.utc(2026, 7, 27));
      expect(h.state.cells((cell) => cell.isInFuture), isEmpty);
      expect(h.state.picker!.canGoNext, isTrue);
      h.commands.pressPickerNext();
      expect(h.state.picker!.title, 'September 2026');
      expect(h.stats.asked, hasLength(2));
    });
  }

  test('the days begin on Sunday where the week does', () async {
    final h = await _open(StatsFrame.week, locale: sundayFirst);
    final picker = h.state.picker!;
    expect(picker.weekdays, ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat']);
    expect(picker.cells.first.date, DateTime.utc(2026, 8, 30));
    expect(h.state.cells((cell) => cell.isChosen), [
      for (var day = 6; day <= 12; day++) '$day',
    ]);
  });
}

void _monthTests() {
  test('the picker of a month has the months of a year', () async {
    final h = await _open(StatsFrame.month);
    expect(await _withListens(h), ['Mar', 'Aug', 'Sep']);
    expect(h.state.picker!.title, '2026');
    expect(h.state.picker!.weekdays, isEmpty);
    expect(h.state.picker!.cells, hasLength(12));
    expect(h.state.cells((cell) => cell.isChosen), ['Sep']);
    expect(h.state.cells((cell) => cell.isInFuture), ['Oct', 'Nov', 'Dec']);
    expect(h.state.picker!.canGoNext, isFalse);

    h.commands.pressPickerPrevious();
    expect(h.state.picker!.title, '2025');
    expect(await _withListens(h), ['Jun']);
    expect(h.state.cells((cell) => cell.isChosen), isEmpty);
    expect(h.state.cells((cell) => cell.isInFuture), isEmpty);
  });
}

void _yearTests() {
  test(
    'the picker of a year has six years, the last of them this one',
    () async {
      final h = await _open(StatsFrame.year);
      expect(await _withListens(h), ['2024', '2025', '2026']);
      expect(h.state.picker!.title, '2021 - 2026');
      expect(h.state.cells((_) => true), [
        ...['2021', '2022', '2023'],
        ...['2024', '2025', '2026'],
      ]);
      expect(h.state.cells((cell) => cell.isChosen), ['2026']);
      expect(h.state.cells((cell) => cell.isInFuture), isEmpty);
      expect(h.state.picker!.canGoNext, isFalse);

      h.commands.pressPickerPrevious();
      expect(h.state.picker!.title, '2015 - 2020');
      expect(await _withListens(h), ['2019']);
      h.commands
        ..pickPeriod(DateTime.utc(2019))
        ..pressPeriod();
      expect(h.state.title, '2019');
      expect(h.state.picker!.title, '2015 - 2020');
    },
  );
}

void _newYearTests() {
  test('a year that begins while the picker is open is on its next page, with '
      'the years after it in the future', () async {
    final h = await StatsHarness.create(
      _listens,
      now: winter(2026, 12, 31, 23, 30),
    );
    await h.open(StatsFrame.year);
    h.commands.pressPeriod();
    h.container.read(appIsInFrontProvider.notifier).changed(false);
    h.clock.advance(const Duration(hours: 1));
    h.container.read(appIsInFrontProvider.notifier).changed(true);

    h.commands.pressPickerNext();
    expect(h.state.picker!.title, '2027 - 2032');
    expect(h.state.cells((cell) => !cell.isInFuture), ['2027']);
  });
}

void _pickTests() {
  test('a pick shows the period of its day and closes the picker; a day in the '
      'future or on no page of it does nothing', () async {
    final h = await _open(StatsFrame.week);
    h.commands
      ..pickPeriod(DateTime.utc(2026, 9, 11))
      ..pickPeriod(DateTime.utc(2026, 5, 5));
    expect(h.state.picker, isNotNull);
    expect(h.stats.asked, hasLength(2));

    // A day of August on the page of September.
    h.commands.pickPeriod(DateTime.utc(2026, 8, 31));
    expect(h.state.picker, isNull);
    expect(h.state.title, '31 Aug - 6 Sep 2026');
    expect((await h.showsNumbers()).listeningTime, '0 h 20 m');

    h.commands.pickPeriod(DateTime.utc(2026, 9));
    expect(h.stats.asked, hasLength(3));
    h.commands.pressPeriod();
    expect(h.state.picker!.title, 'August 2026');
    h.commands.closePicker();
    expect(h.state.picker, isNull);
    expect(h.state.title, '31 Aug - 6 Sep 2026');

    h.commands
      ..pressPeriod()
      ..pressCurrentPeriod();
    expect(h.state.picker, isNull);
    expect(h.state.title, '7 - 13 Sep 2026');
  });

  test('another frame closes the picker, and a pick of the shown period reads '
      'nothing', () async {
    final h = await _open(StatsFrame.month);
    final numbers = h.state.numbers;
    h.commands.pickPeriod(DateTime.utc(2026, 9));
    expect(h.state.picker, isNull);
    expect(h.state.numbers, numbers);
    expect(h.stats.asked, hasLength(1));

    h.commands
      ..pressPeriod()
      ..setFrame(StatsFrame.year);
    expect(h.state.picker, isNull);
  });
}
