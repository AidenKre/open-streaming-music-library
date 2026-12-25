import 'dart:async';

import 'package:frontend/features/downloads/viewmodel/download_quality_prompt.dart';
import 'package:frontend/features/downloads/viewmodel/download_quality_view_model.dart';
import 'package:frontend/features/downloads/viewmodel/downloads_settings_rows.dart';
import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:frontend/models/downloads_usage.dart';
import 'package:frontend/models/track_names.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/media_token_binding.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart' show LibraryLookup;
import 'package:frontend/services/damaged_downloads_provider.dart';
import 'package:frontend/services/device_storage.dart';
import 'package:frontend/services/download/download_queue.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:frontend/services/stale_downloads_provider.dart';
import 'package:riverpod/riverpod.dart';

/// What the app knows now of the downloads.
typedef DownloadsReading = ({
  bool isOffline,

  /// Online, but the server could not be checked.
  bool isWaitingForServer,

  /// The preset for new downloads.
  String quality,
  List<DownloadJob> jobs,

  /// How many tracks the library has of each album with a waiting job, by the
  /// album's id. An album of which that is not known is not in it.
  Map<int, int> albumTrackCounts,
  List<TrackUI> changed,

  /// Null until they have been read.
  List<TrackUI>? damaged,

  /// Null until it has been read.
  DownloadsUsage? usage,

  /// Null when it is not known.
  int? volumeBytes,
});

/// Reads the downloads, and has the caller of [ref] built again when any of it
/// changes.
DownloadsReading watchDownloadsReading(Ref ref) {
  final jobs = ref.watch(downloadManagerListenableProvider).state.jobs;
  final waitingAlbums = {
    for (final job in jobs)
      if (job.isQueued) ?rowAlbumOf(job),
  };
  final isOffline = ref.watch(offlineModeProvider);
  return (
    isOffline: isOffline,
    isWaitingForServer: ref.watch(streamsUnavailableNowProvider) && !isOffline,
    quality: ref.watch(downloadQualityProvider),
    jobs: jobs,
    albumTrackCounts: {
      for (final albumId in waitingAlbums)
        albumId: ?ref.watch(albumDownloadCountsProvider(albumId)).value?.total,
    },
    changed: ref.watch(staleDownloadsProvider).value ?? const [],
    damaged: ref.watch(damagedDownloadsProvider).value,
    usage: ref.watch(downloadedStatsProvider).value,
    volumeBytes: ref.watch(downloadsVolumeBytesProvider).value,
  );
}

/// The rows that the feature adds to the Settings page.
final downloadsSettingsRowsProvider = Provider.autoDispose<List<SettingsRow>>(
  (ref) => [
    downloadQualityRow(
      ref.watch(settingsProvider.select((read) => read.hasValue))
          ? ref.watch(downloadQualityProvider)
          : null,
      isUnreadable: ref.watch(
        settingsProvider.select((read) => read.hasOnlyFailed),
      ),
      onPressed: () => unawaited(
        ref
            .read(downloadQualityCommandsProvider)
            .askQuality(const SetDefaultQuality()),
      ),
    ),
    ...downloadsUsageRows(
      ref.watch(downloadedStatsProvider).value,
      volumeBytes: ref.watch(downloadsVolumeBytesProvider).value,
    ),
  ],
);

/// The id of the album whose row [job] can be part of while it waits. Null
/// without the name of an album: the singles of an artist share an album id and
/// are no album to a person.
int? rowAlbumOf(DownloadJob job) =>
    namesAlbum(job.track.album) ? job.track.albumId : null;
