/// Quality preset names that mirror the backend `transcoder.py` constants.
/// Validation lives here so the UI can offer the same options the server
/// understands without round-tripping.
library;

const String originalQuality = 'original';

/// Ordered from highest to lowest. Used to render dropdowns and to validate
/// settings loaded from `SharedPreferences`.
const List<String> qualityPresets = <String>[
  originalQuality,
  '320',
  '256',
  '192',
  '128',
];

/// The best transcoded preset (AAC): what an "original" request becomes for
/// a codec this device cannot decode (review major 1).
const String transcodedFallbackQuality = '320';

bool isValidQuality(String? quality) {
  if (quality == null) return false;
  return qualityPresets.contains(quality);
}

/// About how many bytes a download in [quality] takes: the size of the file on
/// the server for Original, else the bitrate times the [duration] in seconds.
/// Null while the value it needs is not known.
int? expectedDownloadBytes({
  required String quality,
  required double? duration,
  required int? masterSizeBytes,
}) {
  if (quality == originalQuality) return masterSizeBytes;
  final kbps = int.tryParse(quality);
  if (kbps == null || duration == null) return null;
  return (kbps * 1000 / 8 * duration).round();
}

String qualityLabel(String quality) {
  if (quality == originalQuality) return 'Original';
  return '$quality kbps';
}
