import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/ui/row_download.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/playback/codec_support.dart';
import 'package:frontend/playback/media_token_binding.dart';
import 'package:frontend/services/conversion/conversion_jobs_provider.dart';
import 'package:frontend/services/download/download_queue.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/quality_presets.dart';
import 'package:riverpod/riverpod.dart';

/// How a track in a list stands now.
typedef TrackMarks = ({
  RowDownload download,

  /// Online, for a track that is neither saved nor waiting nor downloading.
  bool offersDownload,

  /// The codec of the track, as a person reads it, when this device cannot play
  /// it.
  String? unsupportedCodec,
  bool canPlay,

  /// Whether it is the current track, also while that is paused.
  bool isPlaying,

  /// Whether a conversion of it is queued or running.
  bool isConverting,
});

/// The marks of [tracks] by their uuid. Has the caller of [ref] built again
/// when any of them changes.
Map<String, TrackMarks> watchTrackMarks(Ref ref, Iterable<TrackUI> tracks) {
  final uuids = {for (final track in tracks) track.uuidId};
  final offline = ref.watch(streamsUnavailableNowProvider);
  final codecs = ref.watch(codecSupportProvider);
  final playing = ref.watch(
    currentTrackProvider.select((track) => track?.uuidId),
  );
  final downloads = ref
      .watch(
        downloadManagerListenableProvider.select(
          (manager) => _ByContent({
            for (final job in manager.state.jobs)
              if (uuids.contains(job.uuidId)) job.uuidId: ?_underWay(job),
          }),
        ),
      )
      .value;
  final converting = ref
      .watch(
        conversionJobsProvider.select(
          (jobs) => _ByContent({
            for (final job in jobs)
              if (job.isActive && uuids.contains(job.uuidId)) job.uuidId,
          }),
        ),
      )
      .value;

  TrackMarks marksOf(TrackUI track) {
    final download = downloads[track.uuidId] ?? _savedDownloadOf(track);
    return (
      download: download,
      offersDownload: !offline && download.canBeDownloaded,
      unsupportedCodec: codecs.unsupportedCodecOf(track),
      canPlay: codecs.availabilityOf([track], offline: offline).canPlay,
      isPlaying: track.uuidId == playing,
      isConverting: converting.contains(track.uuidId),
    );
  }

  return {for (final track in tracks) track.uuidId: marksOf(track)};
}

/// A map or set that a `select` compares by what it holds.
final class _ByContent<T> extends ValueEqual {
  const _ByContent(this.value);

  final T value;

  @override
  List<Object?> get fields => [value];
}

/// Null for a download that has ended: its track says how.
RowDownload? _underWay(DownloadJob job) => switch (job.status) {
  Queued() => const DownloadWaiting(),
  final Active status => DownloadRunning(progress: status.knownProgress),
  Completed() || Failed() => null,
};

RowDownload _savedDownloadOf(TrackUI track) {
  if (track.isDownloadDamaged) return const DownloadDamaged();
  if (!track.isDownloaded) return const NotDownloaded();
  return DownloadSaved(quality: qualityLabelOrNull(track.downloadedQuality));
}
