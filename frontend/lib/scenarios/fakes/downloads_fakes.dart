import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:frontend/models/downloads_usage.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/media_token_binding.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';
import 'package:frontend/services/damaged_downloads_provider.dart';
import 'package:frontend/services/download/download_queue.dart';
import 'package:frontend/services/download_manager.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:frontend/services/stale_downloads_provider.dart';

/// Downloads of tracks of the sample library, in memory: a real queue, of which
/// nothing starts or ends by itself.
class ScenarioDownloads implements DownloadManager {
  ScenarioDownloads({
    this.isOffline = false,
    Map<TrackUI, DownloadStatus> jobs = const {},
    DownloadQueue? queue,
  }) : _queue = queue ?? DownloadQueue() {
    _queue.addAll([
      for (final MapEntry(key: track, value: status) in jobs.entries)
        DownloadJob(track: track, quality: _quality, status: status),
    ]);
  }

  static const _quality = '192';

  final bool isOffline;
  final DownloadQueue _queue;

  List<Override> get overrides => [
    downloadManagerProvider.overrideWithValue(this),
    streamsUnavailableNowProvider.overrideWithValue(isOffline),
    downloadQualityProvider.overrideWithValue(_quality),
    staleDownloadsProvider.overrideWith((_) => Stream.value(const [])),
    damagedDownloadsProvider.overrideWith((_) => Stream.value(const [])),
    downloadedStatsProvider.overrideWith(
      (_) => Stream.value(
        const DownloadsUsage(trackCount: 0, bytes: 0, quality: null),
      ),
    ),
    albumDownloadCountsProvider.overrideWith((_, id) {
      final tracks = sampleLibrary.tracks.where((it) => it.albumId == id);
      return AsyncData((
        downloaded: tracks.where((it) => it.isDownloaded).length,
        total: tracks.length,
      ));
    }),
  ];

  /// The worker takes up [track].
  void start(TrackUI track) => _mark(track, const Active(progress: 0.1));

  /// The last of [track] has come, [bytes] in all.
  void finish(TrackUI track, {required int bytes}) =>
      _mark(track, Completed(sizeBytes: bytes));

  void _mark(TrackUI track, DownloadStatus status) =>
      _queue.markJobByUuid(track.uuidId, (job) => job.withStatus(status));

  @override
  DownloadQueueState get state => _queue.state;

  @override
  void cancelQueued(String uuidId) => _queue.cancelQueued(uuidId);

  @override
  void cancelQueuedJobs(Iterable<String> uuidIds) =>
      _queue.cancelQueuedJobs(uuidIds);

  @override
  Future<void> cancelActive(String uuidId) async {
    if (state.active.any((job) => job.uuidId == uuidId)) {
      _queue.removeJob(uuidId);
    }
  }

  @override
  void clearFinished() => _queue.clearFinished();

  @override
  Future<bool> retryFailed(String uuidId) async {
    final job = state.jobs.firstWhere((job) => job.uuidId == uuidId);
    _queue
      ..removeJob(uuidId)
      ..addAll([job.withStatus(const Queued())]);
    return true;
  }

  @override
  void addListener(VoidCallback listener) => _queue.addListener(listener);

  @override
  void removeListener(VoidCallback listener) => _queue.removeListener(listener);

  @override
  void dispose() => _queue.dispose();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
