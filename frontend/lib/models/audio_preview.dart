import 'package:frontend/models/app/value_equal.dart';

/// What a preview plays: one source, never a queue row.
sealed class PreviewSource extends ValueEqual {
  const PreviewSource();
}

/// A staged upload's original audio (its preview route).
final class StagedUploadPreview extends PreviewSource {
  const StagedUploadPreview(this.itemUuid);
  final String itemUuid;

  @override
  List<Object?> get fields => [itemUuid];
}

/// A library track through its normal stream URL (duplicate audition).
final class LibraryTrackPreview extends PreviewSource {
  const LibraryTrackPreview(this.trackUuid);
  final String trackUuid;

  @override
  List<Object?> get fields => [trackUuid];
}

/// [needsConnection]: offline (no cache); [unavailable]: the token may not go
/// to this server, or there is none.
enum PreviewStatus {
  idle,
  loading,
  playing,
  paused,
  completed,
  needsConnection,
  unavailable,
  failed,
}

/// Whether a preview is active: playing, or still loading (it can be stopped).
bool previewIsActive(PreviewStatus s) =>
    s == PreviewStatus.playing || s == PreviewStatus.loading;

/// What the user is told for a preview status, or null when nothing.
String? previewStatusMessage(PreviewStatus status) => switch (status) {
  PreviewStatus.needsConnection => 'Preview needs a connection',
  PreviewStatus.unavailable => 'Preview unavailable',
  PreviewStatus.failed => "Preview couldn't play",
  PreviewStatus.idle ||
  PreviewStatus.loading ||
  PreviewStatus.playing ||
  PreviewStatus.paused ||
  PreviewStatus.completed => null,
};

/// The one preview there is, and how far it got.
final class PreviewState extends ValueEqual {
  const PreviewState({
    this.source,
    this.status = PreviewStatus.idle,
    this.duration,
    this.position,
  });

  /// Null while there is no preview.
  final PreviewSource? source;
  final PreviewStatus status;

  /// Null while unknown.
  final Duration? duration;

  /// In whole seconds. Null while unknown: until [source] is loaded, and once
  /// it no longer is, unless it is to go on from there.
  final Duration? position;

  /// Why the preview cannot play. Null unless it cannot.
  String? get message => previewStatusMessage(status);

  @override
  List<Object?> get fields => [source, status, duration, position];
}
