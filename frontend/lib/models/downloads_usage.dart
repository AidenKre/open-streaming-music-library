import 'package:frontend/models/app/value_equal.dart';

/// The downloads on this device that play.
final class DownloadsUsage extends ValueEqual {
  const DownloadsUsage({
    required this.trackCount,
    required this.bytes,
    required this.quality,
  });

  final int trackCount;

  /// The room their audio files take. Null when it is not known for each.
  final int? bytes;

  /// The preset they were all downloaded in. Null when they differ or it is
  /// not known for each.
  final String? quality;

  /// '70 tracks downloaded at 192 kbps'.
  String get tracksText => throw UnimplementedError();

  /// '352 MB of 32 GB' on a volume of [volumeBytes], or '352 MB' when that is
  /// not known. Null while [bytes] is.
  String? roomText({required int? volumeBytes}) => throw UnimplementedError();

  /// The part of a volume of [volumeBytes] they take, from 0 to 1. Null while
  /// either is not known.
  double? shareOf({required int? volumeBytes}) => throw UnimplementedError();

  @override
  List<Object?> get fields => [trackCount, bytes, quality];
}
