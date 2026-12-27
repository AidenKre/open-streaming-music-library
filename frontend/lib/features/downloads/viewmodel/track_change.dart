import 'package:frontend/models/app/value_equal.dart';

/// What this device can tell of the change of a track that it has downloaded.
sealed class TrackChange extends ValueEqual {
  const TrackChange();
}

/// Nothing but that there is one.
final class UnknownChange extends TrackChange {
  const UnknownChange();

  @override
  List<Object?> get fields => const [];
}

/// The audio is the same, so its tags or its artwork changed.
final class TagsOrArtworkChange extends TrackChange {
  const TagsOrArtworkChange();

  @override
  List<Object?> get fields => const [];
}

/// The audio of a download beside that of the track on the server, its codecs
/// named as a person reads them ('FLAC'). A bitrate or a size that is not known
/// is null.
final class AudioChange extends TrackChange {
  const AudioChange({
    required this.downloadedCodec,
    required this.downloadedKbps,
    required this.downloadedBytes,
    required this.serverCodec,
    required this.serverKbps,
  });

  final String downloadedCodec;
  final int? downloadedKbps;
  final int? downloadedBytes;
  final String serverCodec;
  final int? serverKbps;

  @override
  List<Object?> get fields => [
    downloadedCodec,
    downloadedKbps,
    downloadedBytes,
    serverCodec,
    serverKbps,
  ];
}
