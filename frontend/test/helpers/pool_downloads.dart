import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/services/download/download_queue.dart';
import 'package:frontend/services/download/track_downloader.dart';
import 'package:frontend/services/download/worker_pool.dart';
import 'package:frontend/services/local_cover_art_store.dart';
import 'package:http/http.dart' as http;

import 'download_job.dart';

/// The downloads of a library, over a server that the test answers for.
class PoolDownloads<S extends http.BaseClient> {
  /// [server] makes the transport; it calls what it is given at each request.
  PoolDownloads(
    AppDatabase db,
    this._files,
    S Function(void Function() onRequest) server, {
    Future<IOSink> Function(File)? open,
  }) {
    this.server = server(_changed);
    final api = testApiClient('http://test:8080', this.server);
    pool = WorkerPool(
      queue: queue,
      downloader: TrackDownloader(
        db: db,
        coverArtStore: LocalCoverArtStore(_files, api),
        directoryProvider: () async => _files,
        apiClient: api,
        onNetworkFailure: () => isOffline = true,
        openPartial: open,
      ),
      isOffline: () => isOffline,
      onCompleted: () {},
      onWorkerFinished: (_) => _changed(),
    );
    api.addNetworkFailureListener(() => isOffline = true);
    queue.addListener(_changed);
    // No download may still write when the folder and the database go.
    addTearDown(pool.reset);
  }

  final Directory _files;
  late final S server;
  final queue = DownloadQueue();
  late final WorkerPool pool;
  bool isOffline = false;
  final _waits = <(bool Function(), Completer<void>)>[];

  void _changed() {
    for (final (isMet, wait) in _waits) {
      if (!wait.isCompleted && isMet()) wait.complete();
    }
  }

  /// Completes at the change or the request that makes [isMet] true.
  Future<void> until(bool Function() isMet) {
    final wait = Completer<void>();
    _waits.add((isMet, wait));
    _changed();
    return wait.future;
  }

  void start(List<String> uuids, {String quality = '320'}) {
    queue.addAll([for (final uuid in uuids) trackJob(uuid, quality: quality)]);
    pool.pump();
  }

  DownloadStatus? statusOf(String uuid) =>
      queue.state.jobs.where((job) => job.uuidId == uuid).firstOrNull?.status;

  bool isAt(String uuid, double progress) => switch (statusOf(uuid)) {
    Active(progress: final now) => now == progress,
    _ => false,
  };

  List<String> get files => [
    for (final file in Directory('${_files.path}/tracks').listSync())
      file.uri.pathSegments.last,
  ];
}
