import 'package:frontend/features/album/album_viewmodel.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/models/duration_text.dart';
import 'package:frontend/models/sample_rate_text.dart';

/// What an album page says of the album, each fact by itself. What is not known
/// is left out.
extension AlbumFacts on AlbumHeader {
  /// '2019', '11 tracks', '41 min'.
  List<String> get collectionFacts => [
    if (year case final year?) '$year',
    countText(trackCount, '1 track', 'tracks'),
    if (length case final length?) _lengthText(length),
  ];

  /// 'FLAC', '44.1 kHz'.
  List<String> get fileFacts => [
    ?codec,
    if (sampleRateHz case final hz?) formatSampleRate(hz),
  ];

  /// '4 of 11 on this device'.
  String get onDeviceText =>
      '${formatCount(downloadedCount)} of ${formatCount(trackCount)} on this '
      'device';

  /// 'Tracks · 11'.
  String get trackLine => 'Tracks · ${formatCount(trackCount)}';
}

/// To the nearest minute: '41 min' for 40:37.
String _lengthText(Duration length) {
  final seconds = length.inSeconds;
  final minutes = (seconds / Duration.secondsPerMinute).round();
  return formatListeningTime(
    seconds < Duration.secondsPerMinute ? seconds.toDouble() : minutes * 60.0,
  );
}
