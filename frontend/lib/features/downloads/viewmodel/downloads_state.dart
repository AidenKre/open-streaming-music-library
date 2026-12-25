import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/downloads_usage.dart';

/// Shown in place of the three lists of jobs while all are empty: that there
/// are no downloads only once the device is known to have none.
const noDownloadsMessage = 'No downloads yet.';
const nothingDownloadingMessage = 'Nothing is downloading.';

/// Shown on the page while [DownloadsState.isOffline], whether or not anything
/// waits.
const downloadsOfflineMessage =
    'Offline. Downloads wait until the server can be reached.';

final class DownloadsState extends ValueEqual {
  DownloadsState({
    required this.status,
    required this.isOffline,
    required this.quality,
    required List<ActiveDownloadRow> active,
    required List<QueuedDownloadRow> queued,
    required List<FinishedDownloadRow> finished,
    required List<ChangedDownloadRow> changed,
    required List<DamagedDownloadRow> damaged,
    required this.usage,
    required this.volumeBytes,
  }) : active = List.unmodifiable(active),
       queued = List.unmodifiable(queued),
       finished = List.unmodifiable(finished),
       changed = List.unmodifiable(changed),
       damaged = List.unmodifiable(damaged);

  /// An [EmptyStatus] while [active], [queued] and [finished] are all empty,
  /// with [noDownloadsMessage] or [nothingDownloadingMessage], else a
  /// [ReadyStatus].
  final LoadStatus status;

  /// True too while the server gives this device nothing. What waits stays
  /// queued meanwhile.
  final bool isOffline;

  /// The quality set for new downloads, as a person reads it ('Original',
  /// '192 kbps').
  final String quality;

  /// Each list of jobs is in the order in which they were queued.
  final List<ActiveDownloadRow> active;
  final List<QueuedDownloadRow> queued;
  final List<FinishedDownloadRow> finished;

  /// The downloads whose track has changed on the server since, but for the
  /// dismissed ones, by title.
  final List<ChangedDownloadRow> changed;

  /// The downloads whose file is there and does not play, by title.
  final List<DamagedDownloadRow> damaged;

  /// Null until it has been read.
  final DownloadsUsage? usage;

  /// The size of the volume that holds the downloads. Null when it is not
  /// known.
  final int? volumeBytes;

  /// How many tracks download now.
  int get activeCount => active.length;

  /// How many tracks wait: each track of an album's row counts.
  int get queuedCount => queued.fold(
    0,
    (count, row) =>
        count +
        switch (row) {
          QueuedTrackRow() => 1,
          QueuedAlbumRow(:final queuedCount) => queuedCount,
        },
  );

  /// Whether a changed download can be downloaded again now.
  bool get offersRedownloadAllChanged =>
      changed.any((row) => row.offersRedownload);

  /// Whether a damaged download can be downloaded again now.
  bool get offersRedownloadAllDamaged =>
      damaged.any((row) => row.offersRedownload);

  @override
  List<Object?> get fields => [
    status,
    isOffline,
    quality,
    active,
    queued,
    finished,
    changed,
    damaged,
    usage,
    volumeBytes,
  ];
}

/// The row of one track. What is not known of it is null.
sealed class TrackDownloadRow extends ValueEqual {
  const TrackDownloadRow({
    required this.id,
    required this.title,
    required this.artist,
    required this.coverArtId,
  });

  /// What the commands of a row take. Never shown.
  final String id;

  /// As a person reads it: a track without a title has its stand-in here.
  final String title;
  final String? artist;
  final int? coverArtId;

  @override
  List<Object?> get fields => [id, title, artist, coverArtId];
}

/// The row of one track that downloads, waits or has ended.
sealed class DownloadJobRow extends TrackDownloadRow {
  const DownloadJobRow({
    required super.id,
    required super.title,
    required super.artist,
    required super.coverArtId,
    required this.quality,
    required this.unplayableCodec,
  });

  /// As a person reads it ('Original', '320 kbps').
  final String quality;

  /// The codec of the original ('ALAC') when this device cannot play it, which
  /// is why [quality] is not the Original that was asked for; else null.
  final String? unplayableCodec;

  @override
  List<Object?> get fields => [...super.fields, quality, unplayableCodec];
}

final class ActiveDownloadRow extends DownloadJobRow {
  const ActiveDownloadRow({
    required super.id,
    required super.title,
    required super.artist,
    required super.coverArtId,
    required super.quality,
    required super.unplayableCodec,
    required this.progress,
    required this.expectedBytes,
  });

  /// Above 0, at most 1. Null until some of it has come.
  final double? progress;

  /// About how much the whole download takes.
  final int? expectedBytes;

  @override
  List<Object?> get fields => [...super.fields, progress, expectedBytes];
}

/// A track that waits, or the waiting tracks of one album.
sealed class QueuedDownloadRow extends ValueEqual {
  const QueuedDownloadRow();

  /// About how much it takes. For an album null while that of one of its
  /// waiting tracks is not known.
  int? get expectedBytes;
}

/// A waiting track that has no album title, or is the only one of its album
/// that waits.
final class QueuedTrackRow extends DownloadJobRow implements QueuedDownloadRow {
  const QueuedTrackRow({
    required super.id,
    required super.title,
    required super.artist,
    required super.coverArtId,
    required super.quality,
    required super.unplayableCodec,
    required this.expectedBytes,
  });

  @override
  final int? expectedBytes;

  @override
  List<Object?> get fields => [...super.fields, expectedBytes];
}

/// The tracks of one album that wait, two or more, at the place of the first.
final class QueuedAlbumRow extends QueuedDownloadRow {
  const QueuedAlbumRow({
    required this.albumId,
    required this.title,
    required this.coverArtId,
    required this.queuedCount,
    required this.trackCount,
    required this.quality,
    required this.unplayableCodec,
    required this.expectedBytes,
  });

  final int albumId;
  final String title;

  /// Null when none of the waiting tracks has a cover.
  final int? coverArtId;

  /// How many of its tracks wait.
  final int queuedCount;

  /// How many tracks the album has in the library; null while not known.
  final int? trackCount;

  /// The quality of all its waiting tracks; null when they differ.
  final String? quality;

  /// The codecs that keep some of them from coming as the Original that was
  /// asked for ('ALAC', 'ALAC or APE'), else null.
  final String? unplayableCodec;

  @override
  final int? expectedBytes;

  @override
  List<Object?> get fields => [
    albumId,
    title,
    coverArtId,
    queuedCount,
    trackCount,
    quality,
    unplayableCodec,
    expectedBytes,
  ];
}

/// A download that has ended, one way or the other.
sealed class FinishedDownloadRow extends DownloadJobRow {
  const FinishedDownloadRow({
    required super.id,
    required super.title,
    required super.artist,
    required super.coverArtId,
    required super.quality,
    required super.unplayableCodec,
  });
}

final class SavedDownloadRow extends FinishedDownloadRow {
  const SavedDownloadRow({
    required super.id,
    required super.title,
    required super.artist,
    required super.coverArtId,
    required super.quality,
    required super.unplayableCodec,
    required this.bytes,
  });

  /// The size of the file.
  final int bytes;

  @override
  List<Object?> get fields => [...super.fields, bytes];
}

final class FailedDownloadRow extends FinishedDownloadRow {
  const FailedDownloadRow({
    required super.id,
    required super.title,
    required super.artist,
    required super.coverArtId,
    required super.quality,
    required super.unplayableCodec,
    required this.message,
    required this.offersTryAgain,
  });

  /// The server's own sentence when it refused for good, else a general one.
  final String message;

  /// Online, unless the server refused for good.
  final bool offersTryAgain;

  @override
  List<Object?> get fields => [...super.fields, message, offersTryAgain];
}

/// A download whose track has changed on the server since.
final class ChangedDownloadRow extends TrackDownloadRow {
  const ChangedDownloadRow({
    required super.id,
    required super.title,
    required super.artist,
    required super.coverArtId,
    required this.quality,
    required this.change,
    required this.isRedownloading,
    required this.offersRedownload,
  });

  /// The quality of the file here, as a person reads it.
  final String? quality;

  final TrackChange change;

  /// Whether a new download of it waits or runs.
  final bool isRedownloading;

  /// Online, unless [isRedownloading].
  final bool offersRedownload;

  @override
  List<Object?> get fields => [
    ...super.fields,
    quality,
    change,
    isRedownloading,
    offersRedownload,
  ];
}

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
/// named as a person reads them ('FLAC'). What is not known is null.
final class AudioChange extends TrackChange {
  const AudioChange({
    required this.downloadedCodec,
    required this.downloadedKbps,
    required this.downloadedBytes,
    required this.serverCodec,
    required this.serverKbps,
  });

  final String? downloadedCodec;
  final int? downloadedKbps;
  final int? downloadedBytes;
  final String? serverCodec;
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

/// A download whose file does not play. Its track streams until it has been
/// downloaded again.
final class DamagedDownloadRow extends TrackDownloadRow {
  const DamagedDownloadRow({
    required super.id,
    required super.title,
    required super.artist,
    required super.coverArtId,
    required this.album,
    required this.isRedownloading,
    required this.offersRedownload,
  });

  final String? album;

  /// Whether a new download of it waits or runs.
  final bool isRedownloading;

  /// Online, unless [isRedownloading].
  final bool offersRedownload;

  @override
  List<Object?> get fields => [
    ...super.fields,
    album,
    isRedownloading,
    offersRedownload,
  ];
}
