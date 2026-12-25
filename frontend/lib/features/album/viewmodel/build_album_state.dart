import 'package:frontend/features/album/viewmodel/album_reading.dart';
import 'package:frontend/features/album/viewmodel/album_state.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/duration_text.dart';
import 'package:frontend/models/track_names.dart';
import 'package:frontend/models/ui/album_summary.dart';
import 'package:frontend/models/ui/album_ui.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/codec_support.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/browse/paged_window.dart';
import 'package:frontend/services/library_actions.dart';
import 'package:frontend/services/quality_presets.dart';
import 'package:riverpod/riverpod.dart';

/// The state of an album's page from what the model says ([reading]) and what
/// the page holds itself: the tracks [picked] in select mode, by their uuid,
/// null outside it. A row that has not changed is the same object as in
/// [shownRows].
AlbumState buildAlbumState(
  AlbumReading reading, {
  required bool isBusy,
  required Map<String, TrackUI>? picked,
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
            _row(
              track,
              reading,
              isSelected: picked?.containsKey(track.uuidId) ?? false,
            ),
          ),
    ],
    moreStatus: reading.isGone
        ? const ReadyStatus()
        : reading.tracks.moreStatus(failure: albumRowsFailedMessage),
    canPlay: summary != null && availability.canPlay,
    playOffReason: summary == null
        ? null
        : playOffReasonOf(availability, isOffline: reading.isOffline),
    offersDownload:
        summary != null && !availability.isUnknown && availability.canDownload,
    offersDeleteDownloads: summary != null && summary.downloadedCount > 0,
    canRefresh: !reading.isOffline,
    isBusy: isBusy,
    selection: picked == null ? null : _selection([...picked.values], reading),
  );
}

AlbumSelection _selection(List<TrackUI> picked, AlbumReading reading) {
  if (picked.isEmpty) {
    return const AlbumSelection(count: 0, canPlay: false, playOffReason: null);
  }
  final availability = reading.codecs.availabilityOf(
    picked,
    offline: reading.availability.offline,
  );
  return AlbumSelection(
    count: picked.length,
    canPlay: availability.canPlay,
    playOffReason: playOffReasonOf(availability, isOffline: reading.isOffline),
  );
}

AlbumTrackRow _sameOr(AlbumTrackRow? shown, AlbumTrackRow row) =>
    shown == row ? shown! : row;

LoadStatus _status(AlbumReading reading) {
  final AlbumReading(:summary, :tracks) = reading;
  if (reading.isGone) return const EmptyStatus(message: albumGoneMessage);
  if (tracks.failedEmpty || summary.hasOnlyFailed) {
    return const ErrorStatus(message: albumLoadFailedMessage, canRetry: true);
  }
  return summary.hasValue && tracks.hasFirstRows
      ? const ReadyStatus()
      : const LoadingStatus();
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
  downloadedQuality: qualityLabelOrNull(summary.downloadedQuality),
);

AlbumTrackRow _row(
  TrackUI track,
  AlbumReading reading, {
  required bool isSelected,
}) {
  final summary = reading.summary.value;
  final marks = reading.marks[track.uuidId]!;
  return AlbumTrackRow(
    id: track.uuidId,
    number: track.trackNumber,
    title: trackTitleOrUnknown(track.title),
    length: durationOfSeconds(track.duration),
    artist: summary == null || track.artist == summary.album.artist
        ? null
        : track.artist,
    download: marks.download,
    offersDownload: marks.offersDownload,
    unsupportedCodec: marks.unsupportedCodec,
    canPlay: marks.canPlay,
    isPlaying: marks.isPlaying,
    isConverting: marks.isConverting,
    isSelected: isSelected,
  );
}
