import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:frontend/database/database.dart';
import 'package:frontend/models/downloads_usage.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/media_token_binding.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';
import 'package:frontend/services/damaged_downloads_provider.dart';
import 'package:frontend/services/device_storage.dart';
import 'package:frontend/services/download/download_queue.dart';
import 'package:frontend/services/download_manager.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:frontend/services/stale_downloads_provider.dart';

/// Downloads of tracks of the sample library, in memory: a real queue, of which
/// nothing starts or ends by itself. A download that ends well, or whose file
/// is deleted, is no longer among the changed and the damaged ones.
class ScenarioDownloads implements DownloadManager {
  ScenarioDownloads({
    this.isOffline = false,
    Map<TrackUI, DownloadStatus> jobs = const {},
    DownloadQueue? queue,
    List<TrackUI> changed = const [],
    List<TrackUI> damaged = const [],
    DownloadsUsage usage = const DownloadsUsage(
      trackCount: 0,
      bytes: 0,
      quality: null,
    ),
    this.volumeBytes,
  }) : _queue = queue ?? DownloadQueue(),
       _changed = _Told(changed),
       _damaged = _Told(damaged),
       _usage = _Told(usage) {
    _queue.addAll([
      for (final MapEntry(key: track, value: status) in jobs.entries)
        DownloadJob(track: track, quality: _quality, status: status),
    ]);
  }

  static const _quality = '192';

  final bool isOffline;

  /// Null while the device does not say.
  final int? volumeBytes;
  final DownloadQueue _queue;
  final _Told<List<TrackUI>> _changed;
  final _Told<List<TrackUI>> _damaged;
  final _Told<DownloadsUsage> _usage;

  /// What the downloads take from here on.
  set usage(DownloadsUsage value) => _usage.value = value;

  /// The server has a newer [track] than the one on the device.
  void change(TrackUI track) => _changed.value = [..._changed.value, track];

  List<Override> get overrides => [
    downloadManagerProvider.overrideWithValue(this),
    streamsUnavailableNowProvider.overrideWithValue(isOffline),
    downloadQualityProvider.overrideWithValue(_quality),
    databaseProvider.overrideWithValue(_DismissingDatabase(_changed)),
    staleDownloadsProvider.overrideWith((_) => _changed.watch()),
    damagedDownloadsProvider.overrideWith((_) => _damaged.watch()),
    downloadedStatsProvider.overrideWith((_) => _usage.watch()),
    downloadsVolumeBytesProvider.overrideWith((_) => volumeBytes),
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
  void finish(TrackUI track, {required int bytes}) {
    _mark(track, Completed(sizeBytes: bytes));
    _changed.remove({track.uuidId});
    _damaged.remove({track.uuidId});
  }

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
  Future<int> redownloadStale(
    List<TrackUI> tracks, {
    required String fallbackQuality,
  }) async => _queueAgain(tracks);

  @override
  Future<int> redownloadDamaged(
    List<TrackUI> tracks, {
    required String fallbackQuality,
  }) async => _queueAgain(tracks);

  /// How many of [tracks] could not be queued.
  int _queueAgain(List<TrackUI> tracks) {
    _queue.addAll([
      for (final track in tracks)
        DownloadJob(track: track, quality: _quality, status: const Queued()),
    ]);
    return 0;
  }

  @override
  Future<void> deleteDownload(String uuidId) async {
    cancelQueued(uuidId);
    _damaged.remove({uuidId});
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

/// A value that tells its listeners each new one, as a watch of the database
/// does.
class _Told<T> {
  _Told(this._value);

  T _value;
  final _changes = StreamController<T>.broadcast();

  T get value => _value;
  set value(T value) {
    _value = value;
    _changes.add(value);
  }

  Stream<T> watch() => Stream.multi((listener) {
    listener.add(_value);
    listener.onCancel = _changes.stream.listen(listener.add).cancel;
  });
}

extension on _Told<List<TrackUI>> {
  void remove(Set<String> ids) => value = [
    for (final track in value)
      if (!ids.contains(track.uuidId)) track,
  ];
}

/// Knows of nothing but the changed downloads that are dismissed.
class _DismissingDatabase implements AppDatabase {
  _DismissingDatabase(this._changed);

  final _Told<List<TrackUI>> _changed;

  @override
  Future<void> dismissStaleDownloads(Iterable<String> uuidIds) async =>
      _changed.remove({...uuidIds});

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
