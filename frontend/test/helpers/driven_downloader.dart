import 'dart:async';
import 'dart:io';

import 'package:frontend/database/database.dart';
import 'package:frontend/services/download/download_queue.dart';
import 'package:frontend/services/download/track_downloader.dart';
import 'package:frontend/services/local_cover_art_store.dart';

import 'no_server_api.dart';
import 'test_database.dart';

final _nowhere = Directory('/nowhere');

/// One download the pool asked for, which the test drives.
class DrivenDownload {
  DrivenDownload(this.report);

  final void Function(double progress) report;
  final end = Completer<DownloadOutcome>();

  /// Whether its stream was cancelled.
  bool isStreamCancelled = false;
}

/// Downloads nothing: each download runs until the test ends it or its stream
/// is cancelled.
class DrivenDownloader extends TrackDownloader {
  /// A test that has a database passes it as [db].
  DrivenDownloader({AppDatabase? db, this.hung = const {}})
    : super(
        db: db ?? testDatabase(),
        coverArtStore: LocalCoverArtStore(_nowhere, noServerApi()),
        directoryProvider: () async => _nowhere,
        apiClient: noServerApi(),
      );

  /// The tracks whose downloads run on after their stream is cancelled.
  final Set<String> hung;

  /// The newest download of each track.
  final runs = <String, DrivenDownload>{};

  /// The tracks whose newest download has not ended, oldest first.
  List<String> get running => [
    for (final MapEntry(key: uuid, value: run) in runs.entries)
      if (!run.end.isCompleted) uuid,
  ];

  @override
  Future<DownloadOutcome> download({
    required DownloadJob job,
    required bool Function() generationCheck,
    required void Function(double progress) onProgress,
    required void Function(Future<void> Function() canceller) registerCanceller,
    required void Function() unregisterCanceller,
    bool Function()? isCancelled,
  }) {
    final run = runs[job.uuidId] = DrivenDownload(onProgress);
    registerCanceller(() async {
      run.isStreamCancelled = true;
      if (!hung.contains(job.uuidId)) {
        run.end.complete(DownloadOutcome.cancelled);
      }
    });
    return run.end.future.whenComplete(unregisterCanceller);
  }

  @override
  Future<void> deleteDownloadsForReset() async {}
}
