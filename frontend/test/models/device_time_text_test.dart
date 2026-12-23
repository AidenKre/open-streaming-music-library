import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/device_time_text.dart';
import 'package:intl/intl.dart';

int _utc(int year, int month, int day, [int hour = 0, int minute = 0]) =>
    DateTime.utc(year, month, day, hour, minute).millisecondsSinceEpoch;

DeviceTimeFormatter _fixed(Duration offset) =>
    DeviceTimeFormatter(offsetAt: (_) => offset);

// US Pacific in 2026: daylight time from 8 March 10:00 to 1 November 09:00 UTC.
Duration _pacific(int utcMs) {
  final daylight =
      utcMs >= _utc(2026, 3, 8, 10) && utcMs < _utc(2026, 11, 1, 9);
  return Duration(hours: daylight ? -7 : -8);
}

void _zoneTests() {
  group('DeviceTimeFormatter zone', () {
    test('asks for the offset of the instant it formats', () {
      final asked = <int>[];
      final formatter = DeviceTimeFormatter(
        offsetAt: (utcMs) {
          asked.add(utcMs);
          return const Duration(hours: 2);
        },
      );
      final instant = _utc(2001, 5, 6, 7, 8);

      for (final format in [
        formatter.time,
        formatter.hourLabel,
        formatter.date,
        formatter.dateTime,
      ]) {
        asked.clear();
        format(instant);
        expect(asked, isNotEmpty);
        expect(asked, everyElement(instant));
      }
    });

    test('a zone behind UTC can still be on the previous day', () {
      final formatter = _fixed(const Duration(hours: -8));
      final instant = _utc(2027, 1, 1, 7, 30);

      expect(formatter.date(instant), '31 Dec 2026');
      expect(formatter.dateTime(instant), '31 Dec 2026, 11:30 PM');
    });

    test('a zone ahead of UTC can already be on the next day', () {
      final formatter = _fixed(const Duration(hours: 5, minutes: 30));
      final instant = _utc(2026, 12, 31, 20);

      expect(formatter.date(instant), '1 Jan 2027');
      expect(formatter.time(instant), '1:30 AM');
      expect(formatter.hourLabel(instant), '1 AM');
    });
  });
}

void _clockTests() {
  group('DeviceTimeFormatter 12-hour clock', () {
    final formatter = _fixed(Duration.zero);

    test('midnight and noon read 12 AM and 12 PM', () {
      final midnight = _utc(2026, 6, 15);
      final noon = _utc(2026, 6, 15, 12);

      expect(formatter.hourLabel(midnight), '12 AM');
      expect(formatter.hourLabel(noon), '12 PM');
      expect(formatter.time(midnight), '12:00 AM');
      expect(formatter.time(noon), '12:00 PM');
      expect(formatter.dateTime(midnight), '15 Jun 2026, 12:00 AM');
      expect(formatter.dateTime(noon), '15 Jun 2026, 12:00 PM');
    });

    test('the day axis runs from 12 AM to 11 PM', () {
      final labels = [
        for (var hour = 0; hour < 24; hour++)
          formatter.hourLabel(_utc(2026, 6, 15, hour)),
      ];

      expect(labels, [
        for (final half in ['AM', 'PM'])
          for (final hour in [12, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11])
            '$hour $half',
      ]);
    });

    test('minutes are two digits and the hour is not padded', () {
      expect(formatter.time(_utc(2026, 6, 15, 15, 5)), '3:05 PM');
      expect(formatter.time(_utc(2026, 6, 15, 0, 59)), '12:59 AM');
      expect(formatter.time(_utc(2026, 6, 15, 23, 59)), '11:59 PM');
    });
  });
}

void _daylightSavingTests() {
  group('DeviceTimeFormatter daylight saving', () {
    const formatter = DeviceTimeFormatter(offsetAt: _pacific);

    test('the spring-forward day skips from 1:59 AM to 3:00 AM', () {
      expect(formatter.dateTime(_utc(2026, 3, 8, 8)), '8 Mar 2026, 12:00 AM');
      expect(formatter.time(_utc(2026, 3, 8, 9, 59)), '1:59 AM');
      expect(formatter.time(_utc(2026, 3, 8, 10)), '3:00 AM');
      expect(formatter.hourLabel(_utc(2026, 3, 8, 19)), '12 PM');
      expect(formatter.dateTime(_utc(2026, 3, 9, 7)), '9 Mar 2026, 12:00 AM');
    });

    test('the fall-back day reads 1 AM twice', () {
      expect(formatter.dateTime(_utc(2026, 11, 1, 7)), '1 Nov 2026, 12:00 AM');
      expect(formatter.time(_utc(2026, 11, 1, 8, 30)), '1:30 AM');
      expect(formatter.time(_utc(2026, 11, 1, 9, 30)), '1:30 AM');
      expect(formatter.hourLabel(_utc(2026, 11, 1, 20)), '12 PM');
      expect(formatter.dateTime(_utc(2026, 11, 2, 8)), '2 Nov 2026, 12:00 AM');
    });
  });
}

void _deviceOffsetTests() {
  group('DeviceTimeFormatter device zone', () {
    final instants = [_utc(2026, 1, 15, 12), _utc(2026, 7, 15, 12)];

    test('deviceZoneOffset is the local offset at that instant', () {
      for (final instant in instants) {
        expect(
          deviceZoneOffset(instant),
          DateTime.fromMillisecondsSinceEpoch(instant).timeZoneOffset,
        );
      }
    });

    test('the default formatter shows the device local time', () {
      for (final instant in instants) {
        expect(
          const DeviceTimeFormatter().dateTime(instant),
          DateFormat(
            'd MMM y, h:mm a',
          ).format(DateTime.fromMillisecondsSinceEpoch(instant)),
        );
      }
    });
  });
}

void main() {
  _zoneTests();
  _clockTests();
  _daylightSavingTests();
  _deviceOffsetTests();
}
