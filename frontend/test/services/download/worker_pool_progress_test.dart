import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/download/download_queue.dart';
import 'package:frontend/services/download/track_downloader.dart';
import 'package:frontend/services/download/worker_pool.dart';
import 'package:frontend/services/local_cover_art_store.dart';

import '../../helpers/no_server_api.dart';
import '../../helpers/test_database.dart';

void main() {
  _stepTests();
  _jobTests();
}

final _nowhere = Directory('/nowhere');

/// One download the pool asked for, which the test drives.
class _Run {
  _Run(this.report);

  final void Function(double progress) report;
  final end = Completer<DownloadOutcome>();
}

/// Downloads nothing: each download runs until the test ends it.
class _DrivenDownloader extends TrackDownloader {
  _DrivenDownloader()
    : super(
        db: testDatabase(),
        coverArtStore: LocalCoverArtStore(_nowhere, noServerApi()),
        directoryProvider: () async => _nowhere,
        apiClient: noServerApi(),
      );

  /// The newest download of each track.
  final runs = <String, _Run>{};

  @override
  Future<DownloadOutcome> download({
    required DownloadJob job,
    required bool Function() generationCheck,
    required void Function(double progress) onProgress,
    required void Function(Future<void> Function() canceller) registerCanceller,
    required void Function() unregisterCanceller,
    bool Function()? isCancelled,
  }) => (runs[job.uuidId] = _Run(onProgress)).end.future;
}

/// A pool that downloads [uuids], and its queue.
(DownloadQueue, _DrivenDownloader) _started(List<String> uuids) {
  final queue = DownloadQueue()
    ..addAll([
      for (final uuid in uuids)
        DownloadJob(
          uuidId: uuid,
          title: 't',
          artist: 'a',
          quality: '320',
          status: const Queued(),
        ),
    ]);
  addTearDown(queue.dispose);
  final downloader = _DrivenDownloader();
  WorkerPool(
    queue: queue,
    downloader: downloader,
    isOffline: () => false,
    onCompleted: () {},
  ).pump();
  return (queue, downloader);
}

/// The progress of each running job.
Map<String, double> _progress(DownloadQueue queue) => {
  for (final job in queue.state.jobs)
    if (job.status case Active(:final progress)) job.uuidId: progress,
};

void _stepTests() {
  test('a download that reports 1,000 small steps changes the queue once for '
      'each whole percent, up to the last', () {
    final (queue, downloader) = _started(['a']);
    final shown = <double>[];
    queue.addListener(() => shown.add(_progress(queue)['a']!));

    for (var step = 1; step <= 1000; step++) {
      downloader.runs['a']!.report(step / 1000);
    }

    expect(shown, hasLength(100));
    for (final (i, progress) in shown.indexed) {
      expect(progress, closeTo((i + 1) / 100, 0.0011));
    }
    expect(shown.last, 1);
  });
}

void _jobTests() {
  test('each running download has a percent of its own, and one that starts '
      'again counts from none', () async {
    final (queue, downloader) = _started(['b', 'a']);
    downloader.runs['b']!.report(0.5);
    downloader.runs['a']!.report(0.5);
    downloader.runs['b']!.report(0.504);
    expect(_progress(queue), {'b': 0.5, 'a': 0.5});

    final first = downloader.runs['b']!;
    final startedAgain = Completer<void>();
    queue.addListener(() {
      if (_progress(queue)['b'] == 0 && !startedAgain.isCompleted) {
        startedAgain.complete();
      }
    });
    first.end.complete(DownloadOutcome.networkFailure);
    await startedAgain.future;
    // The queue tells of the new start just before the download is asked for.
    await pumpEventQueue();
    expect(downloader.runs['b'], isNot(same(first)));
    downloader.runs['b']!.report(0.5);
    expect(_progress(queue), {'b': 0.5, 'a': 0.5});
  });
}
