// The one formatter for server times shown to the listener: 12-hour, in the
// device's current timezone. Pure apart from [deviceZoneOffset]: nothing from
// ui/.

/// A zone's offset from UTC at an instant, so the two sides of a
/// daylight-saving change each get their own.
typedef ZoneOffsetAt = Duration Function(int utcMs);

/// The device's local offset at [utcMs].
Duration deviceZoneOffset(int utcMs) => throw UnimplementedError();

final class DeviceTimeFormatter {
  const DeviceTimeFormatter({this.offsetAt = deviceZoneOffset});

  final ZoneOffsetAt offsetAt;

  /// '3:05 PM'.
  String time(int utcMs) => throw UnimplementedError();

  /// A day-axis label, minutes dropped: '12 AM', '1 PM'.
  String hourLabel(int utcMs) => throw UnimplementedError();

  /// '20 Dec 2026'.
  String date(int utcMs) => throw UnimplementedError();

  /// '20 Dec 2026, 3:05 PM'.
  String dateTime(int utcMs) => throw UnimplementedError();
}
