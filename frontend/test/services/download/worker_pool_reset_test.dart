// Downloads that start while a reset waits for older ones, which hang.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/download/download_queue.dart';
import 'package:frontend/services/download/track_downloader.dart';
import 'package:frontend/services/download/worker_pool.dart';

import '../../helpers/download_job.dart';
import '../../helpers/driven_downloader.dart';
import '../../helpers/upload_manager_harness.dart' show ManualTimers;

void main() {
  _limitTests();
  _cancelTests();
}

/// A pool whose downloads of [hung] do not end when they are cancelled.
class _Rig {
  _Rig({required Set<String> hung})
    : downloader = DrivenDownloader(hung: hung) {
    addTearDown(_queue.dispose);
  }

  final DrivenDownloader downloader;
  final _queue = DownloadQueue();
  final _timers = ManualTimers();
  final _resets = <Future<void>>[];
  final _awaitedEnds = <String, Completer<void>>{};

  late final pool = WorkerPool(
    queue: _queue,
    downloader: downloader,
    isOffline: () => false,
    onCompleted: () {},
    timer: _timers.call,
    onWorkerFinished: (uuid) => _awaitedEnds.remove(uuid)?.complete(),
  );

  void add(List<String> uuids) {
    _queue.addAll([for (final uuid in uuids) trackJob(uuid)]);
    pool.pump();
  }

  /// Begins a reset, which then waits for the downloads that hang.
  Future<void> startReset() async {
    final waits = _timers.nextStart;
    _resets.add(pool.reset());
    await waits;
  }

  /// The resets give up on the downloads that hang, and end.
  Future<void> endResets() async {
    _timers.fire(WorkerPool.resetWorkerWaitBound);
    await Future.wait(_resets);
    _resets.clear();
  }

  /// The download of [uuid] ends, and the pool has heard of it.
  Future<void> end(String uuid) {
    final heard = _awaitedEnds[uuid] = Completer<void>();
    downloader.runs[uuid]!.end.complete(DownloadOutcome.success(3));
    return heard.future;
  }
}

void _limitTests() {
  test('a download that starts during a reset takes one of the four places '
      'until it ends', () async {
    const hung = ['h3', 'h2', 'h1'];
    final rig = _Rig(hung: {...hung})..add(hung);
    await rig.startReset();
    rig.add(['b', 'a']);
    expect(rig.downloader.running, [...hung, 'b']);
    await rig.endResets();

    rig.add(['g', 'f', 'e', 'd', 'c']);
    expect(rig.downloader.running, [...hung, 'b', 'g', 'f', 'e']);
    await rig.end('b');
    expect(rig.downloader.running, [...hung, 'g', 'f', 'e', 'd']);
  });

  test('after several resets, two of them at once, during which downloads '
      'started and ended, still four run at a time', () async {
    const hung = ['h1', 'h2', 'h3'];
    final rig = _Rig(hung: {...hung});
    for (final (round, uuid) in hung.indexed) {
      rig.add([uuid]);
      await rig.startReset();
      rig.add(['during$round', 'after$round']);
      final isResetAgain = round == 1;
      if (isResetAgain) await rig.startReset();
      await rig.endResets();
      if (isResetAgain) continue;
      await rig.end('during$round');
      await rig.end('after$round');
    }

    rig.add(['e', 'd', 'c', 'b', 'a']);
    expect(rig.downloader.running, [...hung, 'e', 'd', 'c', 'b']);
  });
}

void _cancelTests() {
  test('a download that starts during a reset can be cancelled after it, and '
      'its place goes to the next', () async {
    final rig = _Rig(hung: {'h'})..add(['h']);
    await rig.startReset();
    rig.add(['b']);
    await rig.endResets();
    rig.add(['f', 'e', 'd', 'c']);

    final cancel = rig.pool.cancelActive('b');
    expect(rig.downloader.runs['b']!.isStreamCancelled, isTrue);
    await cancel;
    expect(rig.downloader.running, ['h', 'f', 'e', 'd', 'c']);
  });
}
