import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/app/value_equal.dart';

/// Shown in place of an album that the library does not have (any more).
const albumGoneMessage = 'This album is no longer in your library.';

/// Shown when an album could not be read and there is nothing of it to show.
const albumLoadFailedMessage = "Couldn't load this album.";

/// Shown after the rows of an album when the last read failed.
const albumRowsFailedMessage = "Couldn't load more tracks.";

final class AlbumState extends ValueEqual {
  AlbumState({
    required this.status,
    required this.tabName,
    required this.syncLine,
    required this.header,
    required List<AlbumRow> rows,
    required this.moreStatus,
    required this.canPlay,
    required this.playOffReason,
    required this.offersDownload,
    required this.offersDeleteDownloads,
    required this.canRefresh,
    required this.isBusy,
    required this.isSelecting,
  }) : assert(!canPlay || playOffReason == null, 'only what is off has one'),
       rows = List.unmodifiable(rows);

  /// Ready once the header and the first rows are there; no later read or sync
  /// changes that, unless the album is gone. That is an [EmptyStatus] with
  /// [albumGoneMessage]. An [ErrorStatus] says [albumLoadFailedMessage] and can
  /// be retried.
  final LoadStatus status;

  /// The name of the tab that is shown.
  final String tabName;

  final SyncLine syncLine;

  /// Null until it has been read, and when the album is gone.
  final AlbumHeader? header;

  /// The tracks read so far, in the album's order.
  final List<AlbumRow> rows;

  /// What stands after [rows]: a [LoadingStatus] while more may follow, an
  /// [ErrorStatus] with [albumRowsFailedMessage] after a failed read, else a
  /// [ReadyStatus].
  final LoadStatus moreStatus;

  /// Whether Play, Shuffle, Play next and Add to queue are on for the album.
  final bool canPlay;

  /// Why they are off; null when they are on, or when that is not known yet.
  final String? playOffReason;

  final bool offersDownload;
  final bool offersDeleteDownloads;
  final bool canRefresh;

  /// Whether a command that plays, queues, downloads or deletes is under way.
  final bool isBusy;

  final bool isSelecting;

  @override
  List<Object?> get fields => [
    status,
    tabName,
    syncLine,
    header,
    rows,
    moreStatus,
    canPlay,
    playOffReason,
    offersDownload,
    offersDeleteDownloads,
    canRefresh,
    isBusy,
    isSelecting,
  ];
}

/// The album and the facts of all its tracks together. What is not known, or
/// differs between the tracks, is null.
final class AlbumHeader extends ValueEqual {
  const AlbumHeader({
    required this.title,
    required this.artist,
    required this.year,
    required this.coverArtId,
    required this.trackCount,
    required this.length,
    required this.codec,
    required this.sampleRateHz,
    required this.downloadedCount,
    required this.downloadedBytes,
    required this.downloadedQuality,
  });

  /// As a person reads it: an album without a name has its stand-in here.
  final String title;
  final String? artist;
  final int? year;
  final int? coverArtId;
  final int trackCount;
  final Duration? length;
  final String? codec;
  final int? sampleRateHz;

  /// How many of the tracks are on this device.
  final int downloadedCount;

  /// The room those take. Null too when there are none.
  final int? downloadedBytes;

  /// The quality those have, as a person reads it ('Original', '320 kbps').
  /// Null too when there are none.
  final String? downloadedQuality;

  @override
  List<Object?> get fields => [
    title,
    artist,
    year,
    coverArtId,
    trackCount,
    length,
    codec,
    sampleRateHz,
    downloadedCount,
    downloadedBytes,
    downloadedQuality,
  ];
}

/// One track of the album. What is not known of it is null.
final class AlbumRow extends ValueEqual {
  const AlbumRow({
    required this.id,
    required this.number,
    required this.title,
    required this.length,
    required this.artist,
    required this.download,
    required this.offersDownload,
    required this.canPlay,
    required this.isPlaying,
    required this.isConverting,
    required this.isSelected,
  });

  /// What the commands of a row take. Never shown.
  final String id;
  final int? number;

  /// As a person reads it: a track without a title has its stand-in here.
  final String title;
  final Duration? length;

  /// Null too when it is the album's artist.
  final String? artist;

  final RowDownload download;

  /// Online, for a track that is neither saved nor waiting nor downloading.
  final bool offersDownload;

  /// Whether the track can play now.
  final bool canPlay;

  /// Whether it is the current track, also while that is paused.
  final bool isPlaying;

  /// Whether a conversion of it is queued or running.
  final bool isConverting;

  final bool isSelected;

  @override
  List<Object?> get fields => [
    id,
    number,
    title,
    length,
    artist,
    download,
    offersDownload,
    canPlay,
    isPlaying,
    isConverting,
    isSelected,
  ];
}

/// How a track stands with this device. A download that is under way counts
/// before the file it will replace.
sealed class RowDownload extends ValueEqual {
  const RowDownload();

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
