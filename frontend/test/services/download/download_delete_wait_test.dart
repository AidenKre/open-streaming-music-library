import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/services/download/bounded_wait.dart';
import 'package:frontend/services/download/download_queue.dart';
import 'package:frontend/services/download/worker_pool.dart';
import 'package:frontend/services/download_manager.dart';
import 'package:frontend/services/quality_presets.dart';

import '../../helpers/download_freeze_world.dart';
import '../../helpers/test_database.dart';
import '../../helpers/upload_manager_harness.dart' show ManualTimers;

// A second request during the wait starts a worker that takes the first
// one's place, so the second delete finds none to wait for and lifts the
// fence while the first still runs.
void _secondDeleteTest() {
  test('a second delete during the wait leaves the running download '
      'fenced', () async {
    final world = await DownloadFreezeWorld.create();
    await world.track('a');
    final downloader = await world.downloader();
    final held = Completer<void>();
    final release = Completer<void>();
    downloader.testHookBeforeRename = (_) async {
      held.complete();
      await release.future;
    };
    final ends = StreamController<String>.broadcast();
    addTearDown(ends.close);
    final queue = DownloadQueue();
    addTearDown(queue.dispose);
    final pool = WorkerPool(
      queue: queue,
      downloader: downloader,
      isOffline: () => false,
      onCompleted: () {},
      timer: world.timers.call,
      onWorkerFinished: ends.add,
    );
    const job = DownloadJob(
      uuidId: 'a',
      title: null,
      artist: null,
      quality: originalQuality,
      status: Queued(),
    );
    queue.addAll([job]);
    pool.pump();
    await held.future;

    final delete = pool.fenceUuid('a');
    final secondEnded = ends.stream.first;
    queue.addAll([job]);
    pool.pump();
    await secondEnded;
    await pool.fenceUuid('a');
    world.timers.fire(WorkerPool.deleteWorkerWaitBound);
    await delete;

    final firstEnded = ends.stream.first;
    release.complete();
    await firstEnded;
    expect((await world.row('a')).filePath, isNull);
    expect(world.files(), isEmpty);
  });
}

void _bulkDeleteTest() {
  test('a bulk delete removes the other files at once and leaves only the '
      "overdue one's", () async {
    final world = await DownloadFreezeWorld.create();
    final manager = await world.manager();
    final stuck = _stick(manager);
    final tracks = [
      for (final uuid in ['a', 'b', 'c'])
        await world.track(uuid, filePath: '$uuid.m4a'),
    ];
    Directory('${world.folder.path}/tracks').createSync();
    for (final uuid in ['a', 'b', 'c']) {
      disk(world.folder, '$uuid.m4a').writeAsBytesSync([9]);
    }
    // A re-download of 'a': it writes another name than the one recorded.
    await manager.enqueueTracksAtQuality([
      tracks.first,
    ], quality: originalQuality);
    await stuck.held;

    final delete = manager.deleteDownloadsForUuids(['a', 'b', 'c']);
    world.timers.fire(WorkerPool.deleteWorkerWaitBound);
    await delete;

    expect(world.files(), contains('a.m4a'));
    expect(world.files(), isNot(contains('b.m4a')));
    expect(world.files(), isNot(contains('c.m4a')));
    final left = await world.db.select(world.db.ownedFileCleanupEntries).get();
    expect(left.map((row) => row.path), ['a.m4a']);

    stuck.release();
    await manager.enqueueTracks([
      await world.track('d'),
    ], quality: originalQuality);
    await manager.enqueueTracksAtQuality([
      tracks.first,
    ], quality: originalQuality);
    await downloadsAre(manager, (s) => s.jobs.every((j) => j.isCompleted));
    await pumpEventQueue();
  });
}

void _coverTest() {
  test(
    'a cover fetched for a download deleted meanwhile is not kept',
    () async {
      final world = await DownloadFreezeWorld.create();
      final manager = await world.manager();
      final track = await world.track('a');
      await world.db
          .into(world.db.trackmetadata)
          .insert(
            TrackmetadataCompanion.insert(
              uuidId: 'a',
              hasAlbumArt: const Value(true),
              coverArtId: const Value(5),
            ),
          );
      // The second request is the cover's: the row is cleared while it runs.
      world.body = () async* {
        if (world.requests == 2) {
          await world.db.update(world.db.tracks).write(clearedDownloadColumns);
        }
        yield [1];
      };

      await manager.enqueueTracks([track], quality: originalQuality);
      await downloadsAre(manager, (s) => s.jobs.single.isCompleted);

      expect(world.requests, 2);
      expect(
        File('${world.folder.path}/cover_art/5.bin').existsSync(),
        isFalse,
      );
    },
  );
}

/// Holds the first download just before its rename, as a stuck disk would:
/// inside the commit step, holding its file's path lock.
({Future<void> held, void Function() release}) _stick(DownloadManager m) {
  final held = Completer<void>();
  final release = Completer<void>();
  m.testHookBeforeRename = (_) async {
    if (held.isCompleted) return;
    held.complete();
    await release.future;
  };
  return (held: held.future, release: release.complete);
}

void _waitTests() {
  test('work that ends in time ends the wait and its timer', () async {
    final timers = ManualTimers();

    await waitAtMost(Future.value(), const Duration(seconds: 1), timers.call);

    expect(timers.active, isEmpty);
  });

  test("work's error in time is passed on", () async {
    await expectLater(
      waitAtMost(
        Future.error(StateError('x')),
        const Duration(seconds: 1),
        ManualTimers().call,
      ),
      throwsStateError,
    );
  });

  test('the bound ends the wait; a later error goes nowhere', () async {
    final timers = ManualTimers();
    final work = Completer<void>();
    final wait = waitAtMost(
      work.future,
      const Duration(seconds: 1),
      timers.call,
    );

    timers.fire();
    await wait;
    work.completeError(StateError('late'));
    await pumpEventQueue();
  });
}

void main() {
  group('waitAtMost', _waitTests);
  _secondDeleteTest();
  _bulkDeleteTest();
  _coverTest();

  late DownloadFreezeWorld world;
  late DownloadManager manager;

  setUp(() async {
    world = await DownloadFreezeWorld.create();
    manager = await world.manager();
  });

  test('a delete waits at most the set time for a running download', () async {
    final stuck = _stick(manager);
    final track = await world.track('a');
    await manager.enqueueTracks([track], quality: originalQuality);
    await stuck.held;

    var deleted = false;
    final delete = manager.deleteDownload('a').then((_) => deleted = true);
    await pumpEventQueue();
    expect(deleted, isFalse);
    world.timers.fire(WorkerPool.deleteWorkerWaitBound);
    await delete;

    expect(manager.state.jobs, isEmpty);
    expect((await world.row('a')).filePath, isNull);

    // Asked for again, it waits for the download that is still running.
    await manager.enqueueTracks([track], quality: originalQuality);
    await pumpEventQueue();
    expect(manager.state.jobs.single.isQueued, isTrue);
    expect(world.requests, 1);

    stuck.release();
    await downloadsAre(manager, (s) => s.jobs.single.isCompleted);
    expect(world.requests, 2);
    expect((await world.row('a')).filePath, 'a.m4a');
    expect(world.files(), ['a.m4a']);
  });

  // The row names a file that is gone, so the download writes that name.
  test('a delete does not wait for the file a stuck download holds', () async {
    final stuck = _stick(manager);
    final track = await world.track('a', filePath: 'a.m4a');
    await manager.enqueueTracks([track], quality: originalQuality);
    await stuck.held;

    final delete = manager.deleteDownloadsForUuids(['a']);
    world.timers.fire(WorkerPool.deleteWorkerWaitBound);
    await delete;

    expect((await world.row('a')).filePath, isNull);
    stuck.release();
    await manager.enqueueTracks([
      await world.track('b'),
    ], quality: originalQuality);
    await manager.cancelActive('a');
    await downloadsAre(manager, (s) => s.jobs.single.isCompleted);
    await pumpEventQueue();
    expect((await world.row('a')).filePath, isNull);
    expect(world.files(), ['b.m4a']);
  });
}
