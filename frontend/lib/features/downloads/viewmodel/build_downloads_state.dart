import 'package:frontend/features/downloads/viewmodel/downloads_reading.dart';
import 'package:frontend/features/downloads/viewmodel/downloads_state.dart';
import 'package:frontend/features/downloads/viewmodel/track_change.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app_info.dart' show isLosslessCodec;
import 'package:frontend/models/known_total.dart';
import 'package:frontend/models/track_names.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/codec_support.dart';
import 'package:frontend/services/download/download_queue.dart';
import 'package:frontend/services/quality_presets.dart';

/// The state of the Downloads page from what the model says ([reading]).
DownloadsState buildDownloadsState(DownloadsReading reading) {
  final DownloadsReading(:isOffline, :isWaitingForServer, :jobs) = reading;
  final canDownload = !isOffline && !isWaitingForServer;
  final pending = {
    for (final job in jobs)
      if (job.isPending) job.uuidId,
  };
  return DownloadsState(
    status: _statusOf(reading),
    isOffline: isOffline,
    isWaitingForServer: isWaitingForServer,
    quality: qualityLabel(reading.quality),
    active: [
      for (final job in jobs)
        if (job.status case final Active status) _activeRow(job, status),
    ],
    queued: _queuedRows(reading),
    finished: _finishedRows(jobs, canDownload: canDownload),
    changed: [
      for (final track in reading.changed)
        _changedRow(
          track,
          canDownload: canDownload,
          isRedownloading: pending.contains(track.uuidId),
        ),
    ],
    damaged: [
      for (final track in reading.damaged ?? const <TrackUI>[])
        _damagedRow(
          track,
          canDownload: canDownload,
          isRedownloading: pending.contains(track.uuidId),
        ),
    ],
    usage: reading.usage,
    volumeBytes: reading.volumeBytes,
  );
}

LoadStatus _statusOf(DownloadsReading reading) {
  if (reading.jobs.isNotEmpty) return const ReadyStatus();
  final hasNone =
      reading.usage?.trackCount == 0 && (reading.damaged?.isEmpty ?? false);
  return EmptyStatus(
    message: hasNone ? noDownloadsMessage : nothingDownloadingMessage,
  );
}

ActiveDownloadRow _activeRow(DownloadJob job, Active status) =>
    ActiveDownloadRow(
      id: job.uuidId,
      title: trackTitleOrUnknown(job.track.title),
      artist: job.track.artist,
      coverArtId: job.track.coverArtId,
      quality: qualityLabel(job.quality),
      unplayableCodec: job.unsupportedCodec,
      progress: status.knownProgress,
      expectedBytes: job.expectedBytes,
    );

/// The waiting jobs by the row they are in, each row at its first job.
List<QueuedDownloadRow> _queuedRows(DownloadsReading reading) {
  final rows = <({int? albumId, String? trackId}), List<DownloadJob>>{};
  for (final job in reading.jobs) {
    if (!job.isQueued) continue;
    final albumId = rowAlbumOf(job);
    final row = (
      albumId: albumId,
      trackId: albumId == null ? job.uuidId : null,
    );
    (rows[row] ??= []).add(job);
  }
  return [
    for (final MapEntry(key: (:albumId, trackId: _), value: jobs)
        in rows.entries)
      if (albumId != null && jobs.length > 1)
        _queuedAlbumRow(albumId, jobs, reading.albumTrackCounts[albumId])
      else
        _queuedTrackRow(jobs.single),
  ];
}

QueuedTrackRow _queuedTrackRow(DownloadJob job) => QueuedTrackRow(
  id: job.uuidId,
  title: trackTitleOrUnknown(job.track.title),
  artist: job.track.artist,
  coverArtId: job.track.coverArtId,
  quality: qualityLabel(job.quality),
  unplayableCodec: job.unsupportedCodec,
  expectedBytes: job.expectedBytes,
);

QueuedAlbumRow _queuedAlbumRow(
  int albumId,
  List<DownloadJob> jobs,
  int? trackCount,
) {
  final qualities = {for (final job in jobs) job.quality};
  final codecs = {for (final job in jobs) ?job.unsupportedCodec};
  return QueuedAlbumRow(
    albumId: albumId,
    title: jobs.first.track.album!,
    coverArtId: jobs.map((job) => job.track.coverArtId).nonNulls.firstOrNull,
    queuedCount: jobs.length,
    trackCount: trackCount,
    quality: qualities.length == 1
        ? qualityLabel(qualities.single)
        : differentQualities,
    unplayableCodec: codecs.isEmpty ? null : codecs.join(' or '),
    expectedBytes: knownTotal(jobs.map((job) => job.expectedBytes)),
  );
}

/// The failed rows first, so that they are not lost among the saved ones.
List<FinishedDownloadRow> _finishedRows(
  List<DownloadJob> jobs, {
  required bool canDownload,
}) {
  final rows = [
    for (final job in jobs) ?_finishedRow(job, canDownload: canDownload),
  ];
  return [
    ...rows.whereType<FailedDownloadRow>(),
    ...rows.where((row) => row is! FailedDownloadRow),
  ];
}

/// Null for a job that has not ended.
FinishedDownloadRow? _finishedRow(
  DownloadJob job, {
  required bool canDownload,
}) => switch (job.status) {
  Queued() || Active() => null,
  Completed(:final sizeBytes) => SavedDownloadRow(
    id: job.uuidId,
    title: trackTitleOrUnknown(job.track.title),
    artist: job.track.artist,
    coverArtId: job.track.coverArtId,
    quality: qualityLabel(job.quality),
    unplayableCodec: job.unsupportedCodec,
    bytes: sizeBytes,
  ),
  Failed(:final serverSentence, :final canRetry) => FailedDownloadRow(
    id: job.uuidId,
    title: trackTitleOrUnknown(job.track.title),
    artist: job.track.artist,
    coverArtId: job.track.coverArtId,
    quality: qualityLabel(job.quality),
    unplayableCodec: job.unsupportedCodec,
    message: serverSentence ?? downloadJobFailedMessage,
    offersTryAgain: canRetry && canDownload,
  ),
};

ChangedDownloadRow _changedRow(
  TrackUI track, {
  required bool canDownload,
  required bool isRedownloading,
}) => ChangedDownloadRow(
  id: track.uuidId,
  title: trackTitleOrUnknown(track.title),
  artist: track.artist,
  coverArtId: track.coverArtId,
  quality: qualityLabelOrNull(track.downloadedQuality),
  change: _changeOf(track),
  isRedownloading: isRedownloading,
  offersRedownload: canDownload && !isRedownloading,
);

TrackChange _changeOf(TrackUI track) {
  final TrackUI(:downloadedBitrateKbps, :bitrateKbps) = track;
  final downloadedCodec = AudioCodecFamily.labelOf(track.downloadedCodec);
  final serverCodec = AudioCodecFamily.labelOf(track.codec);
  if (downloadedCodec == null || serverCodec == null || mayBeConverted(track)) {
    return const UnknownChange();
  }
  if (downloadedCodec == serverCodec) {
    if (downloadedBitrateKbps == null || bitrateKbps == null) {
      return const UnknownChange();
    }
    if (isKeptAudioCurrent(track)) return const TagsOrArtworkChange();
    // A new cover changes the bitrate of a lossless file too.
    if (isLosslessCodec(track.codec) ?? false) return const UnknownChange();
  }
  return AudioChange(
    downloadedCodec: downloadedCodec,
    downloadedKbps: downloadedBitrateKbps,
    downloadedBytes: track.fileSizeBytes,
    serverCodec: serverCodec,
    serverKbps: bitrateKbps?.round(),
  );
}

DamagedDownloadRow _damagedRow(
  TrackUI track, {
  required bool canDownload,
  required bool isRedownloading,
}) => DamagedDownloadRow(
  id: track.uuidId,
  title: trackTitleOrUnknown(track.title),
  artist: track.artist,
  coverArtId: track.coverArtId,
  album: track.album,
  isRedownloading: isRedownloading,
  offersRedownload: canDownload && !isRedownloading,
);
