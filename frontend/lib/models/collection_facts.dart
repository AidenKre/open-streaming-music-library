import 'package:frontend/models/duration_text.dart';
import 'package:frontend/models/media_kind.dart';

/// '2019', '11 tracks', '41 min': what is known of a collection, each fact by
/// itself.
List<String> factsOfCollection({
  int? year,
  required int trackCount,
  Duration? length,
}) => [
  if (year != null) '$year',
  MediaKind.tracks.countLine(trackCount),
  if (length != null) _lengthText(length),
];

/// To the nearest minute: '41 min' for 40:37.
String _lengthText(Duration length) {
  final seconds = length.inSeconds;
  final minutes = (seconds / Duration.secondsPerMinute).round();
  return formatListeningTime(
    seconds < Duration.secondsPerMinute ? seconds.toDouble() : minutes * 60.0,
  );
}
