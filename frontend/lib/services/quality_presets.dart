/// Quality preset names that mirror the backend `transcoder.py` constants.
/// Validation lives here so the UI can offer the same options the server
/// understands without round-tripping.
library;

import 'package:frontend/models/ui/track_ui.dart';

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

/// The codec of every file the server converts for a preset.
const String transcodedCodec = 'aac';

bool isValidQuality(String? quality) {
  if (quality == null) return false;
  return qualityPresets.contains(quality);
}

/// Whether the server sends its own file for [quality] and converts nothing: for
/// Original, and for a preset that the file's bitrate, without its fraction, is
/// not above. False while that bitrate is not known.
bool sendsMasterFile({
  required String quality,
  required double? masterBitrateKbps,
}) => throw UnimplementedError();

/// Whether the downloaded file of [track] is, as far as this device can tell,
/// what the server would send for its quality now. A file the server converted
/// tells nothing of a change of the original's own audio.
bool isKeptAudioCurrent(TrackUI track) => throw UnimplementedError();

/// About how many bytes a download in [quality] takes: the size of the file on
/// the server when that is what it sends ([sendsMasterFile]), else the bitrate
/// times the [duration] in seconds. Null while the value it needs is not known.
int? expectedDownloadBytes({
  required String quality,
  required double? duration,
  required int? masterSizeBytes,
  required double? masterBitrateKbps,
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
