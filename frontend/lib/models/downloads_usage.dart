import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/byte_text.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/services/quality_presets.dart';

/// The downloads on this device that play.
final class DownloadsUsage extends ValueEqual {
  const DownloadsUsage({
    required this.trackCount,
    required this.bytes,
    required this.quality,
  });

  /// What the room they take is called.
  static const title = 'On this device';

  final int trackCount;

  /// The room their audio files take. Null when it is not known for each.
  final int? bytes;

  /// The preset they were all downloaded in. Null when they differ or it is
  /// not known for each.
  final String? quality;

  /// '70 tracks downloaded at 192 kbps'.
  String get tracksText {
    final tracks = countText(trackCount, '1 track', 'tracks');
    return switch (quality) {
      null => '$tracks downloaded',
      originalQuality => '$tracks downloaded in original quality',
      final quality => '$tracks downloaded at ${qualityLabel(quality)}',
    };
  }

  /// '352 MB of 32 GB' on a volume of [volumeBytes], or '352 MB' when that is
  /// not known. Null while [bytes] is.
  String? roomText({required int? volumeBytes}) =>
      switch ((bytes, volumeBytes)) {
        (null, _) => null,
        (final bytes?, null) => formatBytesBriefly(bytes),
        (final bytes?, final volumeBytes?) =>
          '${formatBytesBriefly(bytes)} of ${formatBytesBriefly(volumeBytes)}',
      };

  /// The part of a volume of [volumeBytes] they take, from 0 to 1. Null while
  /// either is not known.
  double? shareOf({required int? volumeBytes}) =>
      switch ((bytes, volumeBytes)) {
        (final bytes?, final volumeBytes?) => bytes / volumeBytes,
        _ => null,
      };

  @override
  List<Object?> get fields => [trackCount, bytes, quality];
}
