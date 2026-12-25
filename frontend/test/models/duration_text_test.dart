// The words of a length of time.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/duration_text.dart';

const _hour = 3600.0;
const _day = 24 * _hour;

void _trackTests() {
  test('a time is typed in whole seconds, truncated', () {
    expect(formatTrackTime(const Duration(milliseconds: 108999)), '1:48');
    expect(formatTrackTime(const Duration(hours: 1, seconds: 5)), '1:00:05');
  });
}

void _totalTests() {
  group('a total listening time', () {
    test('is hours and minutes under 100 hours, rounded down', () {
      expect(formatListeningTotal(0), '0 h 0 m');
      expect(formatListeningTotal(59.9), '0 h 0 m');
      expect(formatListeningTotal(5 * _hour + 12 * 60 + 59.9), '5 h 12 m');
      expect(formatListeningTotal(26 * _hour), '26 h 0 m');
      expect(formatListeningTotal(100 * _hour - 0.5), '99 h 59 m');
    });

    test('is days and hours from 100 hours, rounded down', () {
      expect(formatListeningTotal(100 * _hour), '4 d 4 h');
      expect(formatListeningTotal(7 * _day + _hour - 1), '7 d 0 h');
      expect(formatListeningTotal(100 * _day - 0.5), '99 d 23 h');
    });

    test('is years of 365 days with two decimals from 100 days', () {
      expect(formatListeningTotal(100 * _day), '0.27 years');
      expect(formatListeningTotal(365 * _day), '1.00 years');
      expect(formatListeningTotal(912.5 * _day), '2.50 years');
    });
  });
}

void _hoursAndMinutesTests() {
  group('listening time (rounded down)', () {
    final cases = <double, String>{
      0: '0 min',
      0.4: 'Under 1 min',
      59.999: 'Under 1 min',
      60: '1 min',
      119.9: '1 min',
      3599.99: '59 min',
      3600: '1 h',
      3660: '1 h 1 min',
      7199.5: '1 h 59 min',
      36000 + 300: '10 h 5 min',
      1000 * 3600 + 59: '1000 h',
    };
    cases.forEach((seconds, text) {
      test('$seconds s → $text', () {
        expect(formatListeningTime(seconds), text);
      });
    });
  });
}

void main() {
  _trackTests();
  _hoursAndMinutesTests();
  _totalTests();
}
