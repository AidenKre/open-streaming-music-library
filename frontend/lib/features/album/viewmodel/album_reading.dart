import 'package:frontend/features/album/viewmodel/album_state.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/playback_availability.dart';
import 'package:frontend/models/ui/album_summary.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/playback/codec_support.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/browse/paged_window.dart';
import 'package:frontend/services/conversion/conversion_jobs_provider.dart';
import 'package:frontend/services/download/download_queue.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/library_sync_status.dart';
import 'package:riverpod/riverpod.dart';

/// What has been read of an album's tracks, as [PagedWindow] tells it.
typedef AlbumTracksReading = ({
  List<TrackUI> items,
  bool failed,
  bool failedEmpty,
  bool loadedEmpty,
  bool hasMore,
});

/// What the app knows now of an album and of what its page shows beside it.
typedef AlbumReading = ({
  String tabName,
  SyncLine syncLine,
  bool isOffline,

  AsyncValue<AlbumSummary?> summary,

  /// Whether the album was looked up and the library does not have it.
  bool isGone,

  /// Whether the album can play. Its `offline` is true too while the server
  /// gives this device nothing.
  PlaybackAvailability availability,
  AlbumTracksReading tracks,
  CodecSupport codecs,
  DownloadsUnderWay downloads,

  /// The tracks with a conversion that is queued or running.
  Set<String> converting,
  String? playing,
});

/// The downloads that wait or run, by the id of their track.
final class DownloadsUnderWay extends ValueEqual {
  DownloadsUnderWay(Map<String, RowDownload> byTrack)
    : byTrack = Map.unmodifiable(byTrack);

  final Map<String, RowDownload> byTrack;

  @override
  List<Object?> get fields => [byTrack];
}

/// The one provider the view model of an album watches, so that no change
/// reaches it while its page is not drawn (see `keepWhileOpen`).
final albumReadingProvider = Provider.autoDispose
    .family<AlbumReading, AlbumScope>((ref, album) {
      final tracks = ref.watch(albumTracksProvider(album));
      final ids = {for (final track in tracks.items) track.uuidId};
      final summary = ref.watch(albumSummaryProvider(album));
      return (
        tabName: ref.watch(
          navigationProvider.select((navigation) => navigation.tab.label),
        ),
        syncLine: ref.watch(syncLineProvider),
        isOffline: ref.watch(offlineModeProvider),
        summary: summary,
        isGone: summary.hasValue && summary.value == null,
        availability: ref.watch(playbackAvailabilityProvider(album)),
        tracks: (
          items: tracks.items,
          failed: tracks.failed,
          failedEmpty: tracks.failedEmpty,
          loadedEmpty: tracks.loadedEmpty,
          hasMore: tracks.hasMore,
        ),
        codecs: ref.watch(codecSupportProvider),
        downloads: ref.watch(
          downloadManagerListenableProvider.select(
            (manager) => DownloadsUnderWay({
              for (final job in manager.state.jobs)
                if (ids.contains(job.uuidId)) job.uuidId: ?_underWay(job),
            }),
          ),
        ),
        converting: {
          for (final job in ref.watch(conversionJobsProvider))
            if (job.isActive) job.uuidId,
        },
        playing: ref.watch(
          currentTrackProvider.select((track) => track?.uuidId),
        ),
      );
    });

/// The album's tracks in its order, read page by page and live.
final albumTracksProvider = Provider.autoDispose
    .family<PagedWindow<TrackUI>, AlbumScope>((ref, album) {
      final library = ref.watch(browseRepositoryProvider);
      final window = PagedWindow<TrackUI>(
        pageSize: 50,
        watch: ({required limit}) =>
            library.watchTracks(album: album, limit: limit),
      );
      ref.onDispose(window.dispose);
      return window
        ..addListener(ref.notifyListeners)
        ..start();
    });

/// Null for a download that has ended: its track says how.
RowDownload? _underWay(DownloadJob job) => switch (job.status) {
  Queued() => const DownloadWaiting(),
  Active(:final progress) => DownloadRunning(
    progress: progress > 0 ? progress.clamp(0, 1).toDouble() : null,
  ),
  Completed() || Failed() => null,
};
