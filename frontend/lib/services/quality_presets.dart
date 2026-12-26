/// Quality preset names that mirror the backend `transcoder.py` constants.
/// Validation lives here so the UI can offer the same options the server
/// understands without round-tripping.
library;

import 'package:frontend/models/app_info.dart'
    show isDownloadedAudioUnchanged, isLosslessCodec;
import 'package:frontend/models/byte_text.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/codec_support.dart' show AudioCodecFamily;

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

/// Whether the server sends its own file for [quality] and converts nothing:
/// for Original, and for a preset that the bitrate of an MP3 or AAC file,
/// without its fraction, is not above. False while that bitrate is not known.
bool sendsMasterFile({
  required String quality,
  required String? masterCodec,
  required double? masterBitrateKbps,
}) {
  if (quality == originalQuality) return true;
  // The server takes a codec that is not known for a lossy one.
  if (masterCodec != null && isLosslessCodec(masterCodec) != false) {
    return false;
  }
  final preset = int.tryParse(quality);
  final kbps = masterBitrateKbps?.truncate();
  // The server takes a bitrate of 0 for not known.
  return preset != null && kbps != null && kbps > 0 && kbps <= preset;
}

/// Whether the downloaded file of [track] has the codec and bitrate of one that
/// the server converted, which tells nothing of the audio of the original.
bool mayBeConverted(TrackUI track) {
  final preset = '${track.downloadedBitrateKbps}';
  return track.downloadedCodec == transcodedCodec &&
      qualityPresets.contains(preset) &&
      (track.downloadedQuality ?? preset) == preset;
}

/// Whether the downloaded file of [track] is, as far as this device can tell,
/// what the server would send for its quality now. One that the server
/// converted ([mayBeConverted]) counts as that while the server would convert
/// it again.
bool isKeptAudioCurrent(TrackUI track) {
  final quality = track.downloadedQuality;
  if (quality != null &&
      mayBeConverted(track) &&
      !sendsMasterFile(
        quality: quality,
        masterCodec: track.codec,
        masterBitrateKbps: track.bitrateKbps,
      )) {
    return true;
  }
  return isDownloadedAudioUnchanged(
    downloadedCodec: track.downloadedCodec,
    codec: track.codec,
    downloadedBitrateKbps: track.downloadedBitrateKbps?.toDouble(),
    bitrateKbps: track.bitrateKbps,
  );
}

/// About how many bytes a download in [quality] takes: the size of the file on
/// the server when that is what it sends ([sendsMasterFile]), else the bitrate
/// times the [duration] in seconds. Null while the value it needs is not known.
int? expectedDownloadBytes({
  required String quality,
  required double? duration,
  required int? masterSizeBytes,
  required String? masterCodec,
  required double? masterBitrateKbps,
}) {
  if (sendsMasterFile(
    quality: quality,
    masterCodec: masterCodec,
    masterBitrateKbps: masterBitrateKbps,
  )) {
    return masterSizeBytes;
  }
  final kbps = int.tryParse(quality);
  if (kbps == null || duration == null) return null;
  return _convertedBytes(kbps, duration);
}

/// [expectedDownloadBytes] for the file of [track].
int? expectedTrackDownloadBytes(TrackUI track, {required String quality}) =>
    expectedDownloadBytes(
      quality: quality,
      duration: track.duration,
      masterSizeBytes: track.masterSizeBytes,
      masterCodec: track.codec,
      masterBitrateKbps: track.bitrateKbps,
    );

int _convertedBytes(int kbps, double seconds) =>
    (kbps * 1000 / 8 * seconds).round();

String qualityLabel(String quality) {
  if (quality == originalQuality) return 'Original';
  return '$quality kbps';
}

/// Null when the [quality] of a download is not known.
String? qualityLabelOrNull(String? quality) =>
    quality == null ? null : qualityLabel(quality);

/// What music in [quality] uses: 'AAC · about 144 MB an hour'. A brief one
/// leaves out 'about'.
String qualityUsage(String quality, {bool isBrief = false}) {
  final kbps = int.tryParse(quality);
  final (kind, bytes) = kbps == null
      ? ('As is', _originalBytesAnHour)
      : (AudioCodecFamily.nameOf(transcodedCodec), _convertedBytes(kbps, 3600));
  final size = formatBytesBriefly(bytes);
  return '$kind · ${isBrief ? '' : 'about '}$size an hour';
}

/// Of a usual FLAC file, with 960 kbps, to the nearest ten megabytes.
const _originalBytesAnHour = 430000000;
