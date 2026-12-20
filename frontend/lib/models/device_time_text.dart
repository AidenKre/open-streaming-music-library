// The one formatter for server times shown to the listener: 12-hour, in the
// device's current timezone. Pure apart from [deviceZoneOffset]: nothing from
// ui/.

/// A zone's offset from UTC at an instant, so the two sides of a
/// daylight-saving change each get their own.
typedef ZoneOffsetAt = Duration Function(int utcMs);

/// The device's local offset at [utcMs].
Duration deviceZoneOffset(int utcMs) =>
    DateTime.fromMillisecondsSinceEpoch(utcMs).timeZoneOffset;

const _months = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

DateTime _wallClock(ZoneOffsetAt offsetAt, int utcMs) =>
    DateTime.fromMillisecondsSinceEpoch(
      utcMs + offsetAt(utcMs).inMilliseconds,
      isUtc: true,
    );

int _hour12(DateTime wall) => wall.hour % 12 == 0 ? 12 : wall.hour % 12;

String _meridiem(DateTime wall) => wall.hour < 12 ? 'AM' : 'PM';

String _clock(DateTime wall) =>
    '${_hour12(wall)}:${wall.minute.toString().padLeft(2, '0')} '
    '${_meridiem(wall)}';

String _day(DateTime wall) =>
    '${wall.day} ${_months[wall.month - 1]} ${wall.year}';

final class DeviceTimeFormatter {
  const DeviceTimeFormatter({this.offsetAt = deviceZoneOffset});

  final ZoneOffsetAt offsetAt;

  /// '3:05 PM'.
  String time(int utcMs) => _clock(_wallClock(offsetAt, utcMs));

  /// A day-axis label, minutes dropped: '12 AM', '1 PM'.
  String hourLabel(int utcMs) {
    final wall = _wallClock(offsetAt, utcMs);
    return '${_hour12(wall)} ${_meridiem(wall)}';
  }

  /// '20 Dec 2026'.
  String date(int utcMs) => _day(_wallClock(offsetAt, utcMs));

  /// '20 Dec 2026, 3:05 PM'.
  String dateTime(int utcMs) {
    final wall = _wallClock(offsetAt, utcMs);
    return '${_day(wall)}, ${_clock(wall)}';
  }
}
