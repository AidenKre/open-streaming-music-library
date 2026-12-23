import 'package:drift/drift.dart';
import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/ui/album_ui.dart';

/// An album with the facts of all its tracks together. A fact that is not
/// known for every track it is about, or that differs between them, is null.
final class AlbumSummary extends ValueEqual {
  const AlbumSummary({
    required this.album,
    required this.trackCount,
    required this.duration,
    required this.codec,
    required this.sampleRateHz,
    required this.downloadedCount,
    required this.downloadedBytes,
    required this.downloadedQuality,
  });

  final AlbumUI album;
  final int trackCount;

  /// The length of all tracks together, in seconds.
  final double? duration;

  /// The codec and sample rate of the tracks in the library, whatever a
  /// download was converted to.
  final String? codec;
  final int? sampleRateHz;

  /// How many tracks are on this device (`TrackUI.isDownloaded`).
  final int downloadedCount;

  /// The room those tracks take. Null too when there are none.
  final int? downloadedBytes;

  /// The quality preset those tracks were downloaded in. Null too when there
  /// are none.
  final String? downloadedQuality;

  factory AlbumSummary.fromQueryRow(QueryRow row) => throw UnimplementedError();

  @override
  List<Object?> get fields => [
    album,
    trackCount,
    duration,
    codec,
    sampleRateHz,
    downloadedCount,
    downloadedBytes,
    downloadedQuality,
  ];
}
