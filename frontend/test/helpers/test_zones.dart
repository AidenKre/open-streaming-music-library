// Time zones written out as offset functions, so no test depends on the
// machine's own zone.

int utcMs(int year, int month, int day, [int hour = 0, int minute = 0]) =>
    DateTime.utc(year, month, day, hour, minute).millisecondsSinceEpoch;

Duration Function(int) fixedZone(Duration offset) =>
    (_) => offset;

/// US Pacific, 2026 to 2028: daylight time from the second Sunday of March at
/// 10:00 UTC to the first Sunday of November at 09:00 UTC.
Duration pacificZone(int instant) {
  final daylight = [
    (utcMs(2026, 3, 8, 10), utcMs(2026, 11, 1, 9)),
    (utcMs(2027, 3, 14, 10), utcMs(2027, 11, 7, 9)),
    (utcMs(2028, 3, 12, 10), utcMs(2028, 11, 5, 9)),
  ].any((span) => instant >= span.$1 && instant < span.$2);
  return Duration(hours: daylight ? -7 : -8);
}
