import 'package:frontend/features/downloads/viewmodel/downloads_reading.dart';
import 'package:frontend/features/downloads/viewmodel/downloads_state.dart';
import 'package:frontend/features/downloads/viewmodel/track_change.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/known_total.dart';
import 'package:frontend/models/track_names.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/codec_support.dart';
import 'package:frontend/services/download/download_queue.dart';
import 'package:frontend/services/quality_presets.dart';

/// The state of the Downloads page from what the model says ([reading]).
DownloadsState buildDownloadsState(DownloadsReading reading) {
  final DownloadsReading(:isOffline, :jobs) = reading;
  final pending = {
    for (final job in jobs)
      if (job.isPending) job.uuidId,
  };
  return DownloadsState(
    status: _statusOf(reading),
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
      for (final track in reading.damaged ?? const <TrackUI>[])
        _damagedRow(
          track,
          isOffline: isOffline,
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
    quality: qualities.length == 1 ? qualityLabel(qualities.single) : null,
    unplayableCodec: codecs.isEmpty ? null : codecs.join(' or '),
    expectedBytes: knownTotal(jobs.map((job) => job.expectedBytes)),
  );
}

/// Null for a job that has not ended.
FinishedDownloadRow? _finishedRow(DownloadJob job, {required bool isOffline}) =>
    switch (job.status) {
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
  quality: qualityLabelOrNull(track.downloadedQuality),
  change: _changeOf(track),
  isRedownloading: isRedownloading,
  offersRedownload: !isOffline && !isRedownloading,
);

TrackChange _changeOf(TrackUI track) {
  final isAudioKnown = [
    track.downloadedCodec,
    track.downloadedBitrateKbps,
    track.codec,
    track.bitrateKbps,
  ].every((value) => value != null);
  if (!isAudioKnown || _mayBeConverted(track)) return const UnknownChange();
  return isKeptAudioCurrent(track)
      ? const TagsOrArtworkChange()
      : AudioChange(
          downloadedCodec: AudioCodecFamily.labelOf(track.downloadedCodec),
          downloadedKbps: track.downloadedBitrateKbps,
          downloadedBytes: track.fileSizeBytes,
          serverCodec: AudioCodecFamily.labelOf(track.codec),
          serverKbps: track.bitrateKbps?.round(),
        );
}

/// Whether the downloaded file of [track] has the codec and bitrate of one that
/// the server converted, which tells nothing of the audio of the original.
bool _mayBeConverted(TrackUI track) {
  final preset = '${track.downloadedBitrateKbps}';
  return track.downloadedCodec == transcodedCodec &&
      qualityPresets.contains(preset) &&
      (track.downloadedQuality ?? preset) == preset;
}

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
