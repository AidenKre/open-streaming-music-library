import 'package:frontend/features/downloads/viewmodel/downloads_reading.dart';
import 'package:frontend/features/downloads/viewmodel/downloads_state.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app_info.dart' show isDownloadedAudioUnchanged;
import 'package:frontend/models/track_names.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/services/download/download_queue.dart';
import 'package:frontend/services/download/known_progress.dart';
import 'package:frontend/services/quality_presets.dart';

/// The state of the Downloads page from what the model says ([reading]).
DownloadsState buildDownloadsState(DownloadsReading reading) {
  final DownloadsReading(:isOffline, :jobs, :stats) = reading;
  final pending = {
    for (final job in jobs)
      if (job.isQueued || job.isActive) job.uuidId,
  };
  return DownloadsState(
    status: jobs.isEmpty
        ? const EmptyStatus(message: noDownloadsMessage)
        : const ReadyStatus(),
    isOffline: isOffline,
    quality: qualityLabel(reading.quality),
    active: [
      for (final job in jobs)
        if (job.status case final Active status) _activeRow(job, status),
    ],
    queued: _queuedRows(reading),
    finished: [
      for (final job in jobs) ?_finishedRow(job, isOffline: isOffline),
    ],
    changed: [
      for (final track in reading.changed)
        _changedRow(
          track,
          isOffline: isOffline,
          isRedownloading: pending.contains(track.uuidId),
        ),
    ],
    damaged: [
      for (final track in reading.damaged)
        _damagedRow(
          track,
          isOffline: isOffline,
          isRedownloading: pending.contains(track.uuidId),
        ),
    ],
    usage: stats == null
        ? null
        : DownloadsUsage(
            trackCount: stats.count,
            // No file is empty: a sum of 0 has no known size in it.
            bytes: stats.totalBytes > 0 ? stats.totalBytes : null,
          ),
  );
}

ActiveDownloadRow _activeRow(DownloadJob job, Active status) =>
    ActiveDownloadRow(
      id: job.uuidId,
      title: trackTitleOrUnknown(job.title),
      artist: job.artist,
      coverArtId: job.coverArtId,
      quality: qualityLabel(job.quality),
      unplayableCodec: job.unsupportedCodec,
      progress: knownProgress(status),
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
  title: trackTitleOrUnknown(job.title),
  artist: job.artist,
  coverArtId: job.coverArtId,
  quality: qualityLabel(job.quality),
  unplayableCodec: job.unsupportedCodec,
  expectedBytes: job.expectedBytes,
);

QueuedAlbumRow _queuedAlbumRow(
  int albumId,
  List<DownloadJob> jobs,
  int? trackCount,
) => QueuedAlbumRow(
  albumId: albumId,
  title: jobs.first.albumTitle!,
  coverArtId: jobs.map((job) => job.coverArtId).nonNulls.firstOrNull,
  queuedCount: jobs.length,
  trackCount: trackCount,
  expectedBytes: _totalExpectedBytes(jobs),
);

/// Null while that of one of [jobs] is not known: never a partial sum.
int? _totalExpectedBytes(List<DownloadJob> jobs) {
  var total = 0;
  for (final job in jobs) {
    final bytes = job.expectedBytes;
    if (bytes == null) return null;
    total += bytes;
  }
  return total;
}

/// Null for a job that has not ended.
FinishedDownloadRow? _finishedRow(DownloadJob job, {required bool isOffline}) =>
    switch (job.status) {
      Queued() || Active() => null,
      Completed(:final sizeBytes) => SavedDownloadRow(
        id: job.uuidId,
        title: trackTitleOrUnknown(job.title),
        artist: job.artist,
        coverArtId: job.coverArtId,
        quality: qualityLabel(job.quality),
        unplayableCodec: job.unsupportedCodec,
        bytes: sizeBytes,
      ),
      Failed(:final serverSentence, :final canRetry) => FailedDownloadRow(
        id: job.uuidId,
        title: trackTitleOrUnknown(job.title),
        artist: job.artist,
        coverArtId: job.coverArtId,
        quality: qualityLabel(job.quality),
        unplayableCodec: job.unsupportedCodec,
        message: serverSentence ?? downloadJobFailedMessage,
        offersTryAgain: canRetry && !isOffline,
      ),
    };

ChangedDownloadRow _changedRow(
  TrackUI track, {
  required bool isOffline,
  required bool isRedownloading,
}) => ChangedDownloadRow(
  id: track.uuidId,
  title: trackTitleOrUnknown(track.title),
  artist: track.artist,
  coverArtId: track.coverArtId,
  quality: switch (track.downloadedQuality) {
    final quality? => qualityLabel(quality),
    null => null,
  },
  audioChange: _audioChange(track),
  isRedownloading: isRedownloading,
  offersRedownload: !isOffline && !isRedownloading,
);

AudioChange? _audioChange(TrackUI track) =>
    isDownloadedAudioUnchanged(
      downloadedCodec: track.downloadedCodec,
      codec: track.codec,
      downloadedBitrateKbps: track.downloadedBitrateKbps?.toDouble(),
      bitrateKbps: track.bitrateKbps,
    )
    ? null
    : AudioChange(
        downloadedCodec: track.downloadedCodec,
        downloadedKbps: track.downloadedBitrateKbps,
        downloadedBytes: track.fileSizeBytes,
        serverCodec: track.codec,
        serverKbps: track.bitrateKbps?.round(),
      );

DamagedDownloadRow _damagedRow(
  TrackUI track, {
  required bool isOffline,
  required bool isRedownloading,
}) => DamagedDownloadRow(
  id: track.uuidId,
  title: trackTitleOrUnknown(track.title),
  artist: track.artist,
  coverArtId: track.coverArtId,
  album: track.album,
  isRedownloading: isRedownloading,
  offersRedownload: !isOffline && !isRedownloading,
);
