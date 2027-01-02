// The words for server times shown to the listener: 12-hour, in the device's
// current timezone.

import 'package:intl/intl.dart';

/// A zone's offset from UTC at an instant, so the two sides of a
/// daylight-saving change each get their own.
typedef ZoneOffsetAt = Duration Function(int utcMs);

Duration deviceZoneOffset(int utcMs) =>
    DateTime.fromMillisecondsSinceEpoch(utcMs).timeZoneOffset;

/// [offsetAt]'s wall clock at [utcMs], carried in a UTC [DateTime] so its
/// fields read and print without the device's own offset applied.
DateTime wallClockAt(int utcMs, ZoneOffsetAt offsetAt) =>
    DateTime.fromMillisecondsSinceEpoch(
      utcMs + offsetAt(utcMs).inMilliseconds,
      isUtc: true,
    );

/// The date [utcMs] falls on in [offsetAt]'s zone, as a UTC midnight.
DateTime localDateOf(int utcMs, {ZoneOffsetAt offsetAt = deviceZoneOffset}) {
  final wall = wallClockAt(utcMs, offsetAt);
  return DateTime.utc(wall.year, wall.month, wall.day);
}

/// How long ago the day of [utcMs] was at [nowUtcMs], counted in calendar days
/// of [offsetAt]'s zone. A time ahead of now reads as today.
String howLongAgo(
  int utcMs, {
  required int nowUtcMs,
  ZoneOffsetAt offsetAt = deviceZoneOffset,
}) {
  final day = localDateOf(utcMs, offsetAt: offsetAt);
  final today = localDateOf(nowUtcMs, offsetAt: offsetAt);
  final days = today.difference(day).inDays;
  if (days <= 0) return 'today';
  if (days == 1) return 'yesterday';
  if (days < 7) return DateFormat('EEEE').format(day);
  if (days < 14) return 'last week';
  if (days < 28) return '${days ~/ 7} weeks ago';
  final months = (today.year - day.year) * 12 + today.month - day.month;
  if (months == 1) return 'last month';
  return DateFormat(months < 12 ? 'MMMM' : 'MMMM y').format(day);
}

final class DeviceTimeFormatter {
  const DeviceTimeFormatter({this.offsetAt = deviceZoneOffset});

  final ZoneOffsetAt offsetAt;

  String time(int utcMs) => _format('h:mm a', utcMs);

  /// A day-axis label, minutes dropped.
  String hourLabel(int utcMs) => _format('h a', utcMs);

  String date(int utcMs) => _format('d MMM y', utcMs);

  String dayAndMonth(int utcMs) => _format('d MMM', utcMs);

  String dateTime(int utcMs) => _format('d MMM y, h:mm a', utcMs);

  String _format(String pattern, int utcMs) =>
      DateFormat(pattern).format(wallClockAt(utcMs, offsetAt));
}
