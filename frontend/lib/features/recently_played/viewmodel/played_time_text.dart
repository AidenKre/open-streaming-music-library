import 'package:frontend/models/device_time_text.dart';

/// When a track was last played, as its row says it at [nowUtcMs]: the clock
/// time of a play from today, else the words of [howLongAgo]. Today is the
/// calendar day of [offsetAt]'s zone.
String playedTimeText(
  int playedAtUtcMs, {
  required int nowUtcMs,
  ZoneOffsetAt offsetAt = deviceZoneOffset,
}) {
  final day = localDateOf(playedAtUtcMs, offsetAt: offsetAt);
  final today = localDateOf(nowUtcMs, offsetAt: offsetAt);
  return day == today
      ? DeviceTimeFormatter(offsetAt: offsetAt).time(playedAtUtcMs)
      : howLongAgo(playedAtUtcMs, nowUtcMs: nowUtcMs, offsetAt: offsetAt);
}
