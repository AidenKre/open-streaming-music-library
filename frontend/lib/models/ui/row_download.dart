import 'package:frontend/models/app/value_equal.dart';

/// How a track stands with this device. A download that is under way counts
/// before the file it will replace.
sealed class RowDownload extends ValueEqual {
  const RowDownload();

  /// Whether a download can be started. What is under way or saved needs none.
  bool get canBeDownloaded => switch (this) {
    NotDownloaded() || DownloadDamaged() => true,
    DownloadWaiting() || DownloadRunning() || DownloadSaved() => false,
  };

  @override
  List<Object?> get fields => const [];
}

final class NotDownloaded extends RowDownload {
  const NotDownloaded();
}

final class DownloadWaiting extends RowDownload {
  const DownloadWaiting();
}

final class DownloadRunning extends RowDownload {
  const DownloadRunning({required this.progress});

  /// Above 0, at most 1. Null until some of it has come.
  final double? progress;

  @override
  List<Object?> get fields => [progress];
}

final class DownloadSaved extends RowDownload {
  const DownloadSaved({required this.quality});

  /// As a person reads it ('Original', '320 kbps').
  final String? quality;

  @override
  List<Object?> get fields => [quality];
}

/// The file is there and does not play.
final class DownloadDamaged extends RowDownload {
  const DownloadDamaged();
}
