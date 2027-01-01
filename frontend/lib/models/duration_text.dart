import 'package:frontend/models/count_text.dart';

/// [seconds] as a [Duration], to the millisecond. Unknown stays null, never
/// zero.
Duration? durationOfSeconds(double? seconds) =>
    seconds == null ? null : Duration(milliseconds: (seconds * 1000).round());

/// `m:ss`, `h:mm:ss` from one hour, or `d:hh:mm:ss` from one day. Whole
/// seconds are truncated, not rounded.
String formatTrackDuration(double seconds) {
  final totalSeconds = seconds.truncate();
  final s = totalSeconds % 60;
  final minutes = (totalSeconds ~/ 60) % 60;
  final hours = (totalSeconds ~/ 3600) % 24;
  final days = totalSeconds ~/ 86400;

  final ss = s.toString().padLeft(2, '0');
  final mm = minutes.toString().padLeft(2, '0');
  final hh = hours.toString().padLeft(2, '0');
  if (days > 0) return '$days:$hh:$mm:$ss';
  if (hours > 0) return '$hours:$mm:$ss';
  return '$minutes:$ss';
}

/// [time], a length or a place in a track, as [formatTrackDuration] has it.
String formatTrackTime(Duration time) =>
    formatTrackDuration(time.inSeconds.toDouble());

/// The [position] in a track of [length] as it is spoken: '1:48 of 4:12'.
String formatPlaceInTrack(Duration position, Duration length) =>
    '${formatTrackTime(position)} of ${formatTrackTime(length)}';

const _belowOneMinute = 'Under 1 min';

/// [seconds] as hours and minutes, rounded down: '41 min', '1 h 5 min'.
String formatListeningTime(double seconds) {
  if (seconds <= 0) return '0 min';
  if (seconds < 60) return _belowOneMinute;
  final minutes = seconds ~/ 60;
  final h = minutes ~/ 60;
  final m = minutes % 60;
  if (h == 0) return '$m min';
  return m == 0 ? '$h h' : '$h h $m min';
}

/// [seconds] in minutes only, rounded to the nearest one: '202 min'. Less than
/// one is 'Under 1 min'.
String formatInMinutes(double seconds) => seconds < 60
    ? _belowOneMinute
    : '${formatCount((seconds / 60).round())} min';

/// A total listening time: "5 h 12 m" under 100 hours, "4 d 6 h" under 100
/// days, then "0.27 years" of 365 days. Hours and minutes are rounded down.
String formatListeningTotal(double seconds) {
  final minutes = seconds ~/ 60;
  final hours = minutes ~/ 60;
  if (hours < 100) return '$hours h ${minutes % 60} m';
  final days = hours ~/ 24;
  if (days < 100) return '$days d ${hours % 24} h';
  return '${(seconds / (365 * 86400)).toStringAsFixed(2)} years';
}
