import 'package:frontend/features/album/viewmodel/album_reading.dart';
import 'package:frontend/features/album/viewmodel/album_state.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/duration_text.dart';
import 'package:frontend/models/track_names.dart';
import 'package:frontend/models/ui/album_summary.dart';
import 'package:frontend/models/ui/album_ui.dart';
import 'package:frontend/models/ui/row_download.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/codec_support.dart';
import 'package:frontend/services/library_actions.dart';
import 'package:frontend/services/quality_presets.dart';
import 'package:riverpod/riverpod.dart';

/// The state of an album's page from what the model says ([reading]) and what
/// the page holds itself. A row that has not changed is the same object as in
/// [shownRows].
AlbumState buildAlbumState(
  AlbumReading reading, {
  required bool isBusy,
  required bool isSelecting,
  required Set<String> selected,
  required List<AlbumTrackRow> shownRows,
}) {
  final summary = reading.summary.value;
  final availability = reading.availability;
  final shown = {for (final row in shownRows) row.id: row};
  return AlbumState(
    status: _status(reading),
    tabName: reading.tabName,
    syncLine: reading.syncLine,
    header: summary == null ? null : _header(summary),
    rows: [
      if (!reading.isGone)
        for (final track in reading.tracks.items)
          _sameOr(
            shown[track.uuidId],
            _row(track, reading, isSelected: selected.contains(track.uuidId)),
          ),
    ],
    moreStatus: _moreStatus(reading),
    canPlay: summary != null && availability.canPlay,
    playOffReason: summary == null ? null : playOffReasonOf(availability),
    offersDownload:
        summary != null && !availability.isUnknown && availability.canDownload,
    offersDeleteDownloads: summary != null && summary.downloadedCount > 0,
    canRefresh: !reading.isOffline,
    isBusy: isBusy,
    isSelecting: isSelecting,
  );
}

AlbumTrackRow _sameOr(AlbumTrackRow? shown, AlbumTrackRow row) =>
    shown == row ? shown! : row;

LoadStatus _status(AlbumReading reading) {
  final AlbumReading(:summary, :tracks) = reading;
  if (reading.isGone) return const EmptyStatus(message: albumGoneMessage);
  if (tracks.failedEmpty || _hasFailed(summary)) {
    return const ErrorStatus(message: albumLoadFailedMessage, canRetry: true);
  }
  final hasRows = tracks.items.isNotEmpty || tracks.loadedEmpty;
  return summary.hasValue && hasRows
      ? const ReadyStatus()
      : const LoadingStatus();
}

/// Whether the last read failed and nothing was read before. It stays so while
/// it is read again.
bool _hasFailed(AsyncValue<AlbumSummary?> summary) =>
    summary.hasError && !summary.hasValue;

LoadStatus _moreStatus(AlbumReading reading) {
  if (reading.isGone) return const ReadyStatus();
  if (reading.tracks.failed) {
    return const ErrorStatus(message: albumRowsFailedMessage, canRetry: true);
  }
  return reading.tracks.hasMore ? const LoadingStatus() : const ReadyStatus();
}

AlbumHeader _header(AlbumSummary summary) => AlbumHeader(
  title: albumDetailTitle(summary.album),
  artist: summary.album.artist,
  year: summary.album.year,
  coverArtId: summary.album.coverArtId,
  trackCount: summary.trackCount,
  length: durationOfSeconds(summary.duration),
  codec: AudioCodecFamily.labelOf(summary.codec),
  sampleRateHz: summary.sampleRateHz,
  downloadedCount: summary.downloadedCount,
  downloadedBytes: summary.downloadedBytes,
  downloadedQuality: _qualityName(summary.downloadedQuality),
);

AlbumTrackRow _row(
  TrackUI track,
  AlbumReading reading, {
  required bool isSelected,
}) {
  final summary = reading.summary.value;
  final offline = reading.availability.offline;
  final download =
      reading.downloads.byTrack[track.uuidId] ?? _downloadOf(track);
  return AlbumTrackRow(
    id: track.uuidId,
    number: track.trackNumber,
    title: trackTitleOrUnknown(track.title),
    length: durationOfSeconds(track.duration),
    artist: summary == null || track.artist == summary.album.artist
        ? null
        : track.artist,
    download: download,
    offersDownload: !offline && download.canBeDownloaded,
    unsupportedCodec: reading.codecs.unsupportedCodecOf(track),
    canPlay: reading.codecs.availabilityOf([track], offline: offline).canPlay,
    isPlaying: track.uuidId == reading.playing,
    isConverting: reading.converting.contains(track.uuidId),
    isSelected: isSelected,
  );
}

RowDownload _downloadOf(TrackUI track) {
  if (track.isDownloadDamaged) return const DownloadDamaged();
  if (!track.isDownloaded) return const NotDownloaded();
  return DownloadSaved(quality: _qualityName(track.downloadedQuality));
}

String? _qualityName(String? quality) =>
    quality == null ? null : qualityLabel(quality);
