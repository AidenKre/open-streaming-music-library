// The one formatter for server times shown to the listener: 12-hour, in the
// device's current timezone.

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

final class DeviceTimeFormatter {
  const DeviceTimeFormatter({this.offsetAt = deviceZoneOffset});

  final ZoneOffsetAt offsetAt;

  String time(int utcMs) => _format('h:mm a', utcMs);

  /// A day-axis label, minutes dropped.
  String hourLabel(int utcMs) => _format('h a', utcMs);

  String date(int utcMs) => _format('d MMM y', utcMs);

  String dateTime(int utcMs) => _format('d MMM y, h:mm a', utcMs);

  String _format(String pattern, int utcMs) =>
      DateFormat(pattern).format(wallClockAt(utcMs, offsetAt));
}
