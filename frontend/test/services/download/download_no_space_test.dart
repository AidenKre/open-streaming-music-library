import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/services/download/download_queue.dart';
import 'package:frontend/services/download/track_downloader.dart';
import 'package:frontend/services/download/worker_pool.dart';
import 'package:frontend/services/download_manager.dart';
import 'package:frontend/services/local_cover_art_store.dart';
import 'package:frontend/services/quality_presets.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mocktail/mocktail.dart';

import '../../helpers/download_freeze_world.dart';

class _Downloader extends Mock implements TrackDownloader {}

bool _noneActive(DownloadQueueState s) => s.active.isEmpty;

void _folderTest(DownloadFreezeWorld Function() world) {
  test('a downloads folder that finds no room pauses the queue too', () async {
    final api = testApiClient(
      'http://test:8080',
      MockClient((_) async => http.Response('', 200)),
    );
    final covers = await LocalCoverArtStore.create(
      directoryProvider: () async => world().folder,
      apiClient: api,
    );
    final noRoom = DownloadManager(
      db: world().db,
      coverArtStore: covers,
      directoryProvider: () async => throw const FileSystemException(
        'Creation failed',
        '',
        OSError('No space left on device', 28),
      ),
      apiClient: api,
    );
    addTearDown(noRoom.dispose);

    await noRoom.enqueueTracks([
      await world().track('a'),
    ], quality: originalQuality);
    await downloadsAre(noRoom, (s) => s.finished.isNotEmpty);

    expect(noRoom.pausedForSpace, isTrue);
    expect(
      (noRoom.state.jobs.single.status as Failed).message,
      FailedNoSpace.sentence,
    );
  });
}

void _resumeKindTest() {
  test('only a failure for lack of room is queued again on resume, not '
      'another one with the same sentence', () {
    final queue = DownloadQueue();
    addTearDown(queue.dispose);
    DownloadJob job(String uuid, DownloadStatus status) => DownloadJob(
      uuidId: uuid,
      title: null,
      artist: null,
      quality: originalQuality,
      status: status,
    );
    queue.addAll([
      job('full', const FailedNoSpace()),
      job(
        'other',
        const Failed(
          message: FailedNoSpace.sentence,
          serverSentence: FailedNoSpace.sentence,
        ),
      ),
    ]);

    WorkerPool(
      queue: queue,
      downloader: _Downloader(),
      isOffline: () => true,
      onCompleted: () {},
    ).resumeAfterNoSpace();

    expect(queue.jobAt(0).status, isA<Queued>());
    expect(queue.jobAt(1).status, isA<Failed>());
  });
}

void main() {
  late DownloadFreezeWorld world;
  late DownloadManager manager;

  setUp(() async {
    world = await DownloadFreezeWorld.create();
    manager = await world.manager();
  });

  /// Five tracks on a full device: four workers fail, the fifth waits.
  Future<void> fillDevice() async {
    world.full = true;
    await manager.enqueueTracks([
      for (var i = 0; i < 5; i++) await world.track('u$i'),
    ], quality: originalQuality);
    await downloadsAre(manager, _noneActive);
  }

  test('a full device ends the download with the message and pauses the '
      'queue', () async {
    await fillDevice();

    final failed = manager.state.finished.toList();
    expect(failed, hasLength(4));
    for (final job in failed) {
      final status = job.status as Failed;
      expect(status.message, FailedNoSpace.sentence);
      expect(status.serverSentence, FailedNoSpace.sentence);
    }
    expect(
      FailedNoSpace.sentence,
      'Not enough space on this device. Downloads are paused.',
    );
    expect(manager.pausedForSpace, isTrue);
    expect(manager.state.queued.map((j) => j.uuidId), ['u4']);
    expect(world.requests, 4);
    expect(world.files(), isEmpty, reason: 'no half-written file stays');
    final row = await world.row('u0');
    expect(row.filePath, isNull);
    expect(row.damagedFilePath, isNull);
    expect(world.networkFailures, 0);
  });

  test('the other resumes and a new download leave the queue paused', () async {
    await fillDevice();
    world.full = false;

    manager.resumeIfPaused();
    manager.resumeAfterBoundServerBack();
    await manager.enqueueTracks([
      await world.track('later'),
    ], quality: originalQuality);

    expect(manager.pausedForSpace, isTrue);
    expect(manager.state.queued.map((j) => j.uuidId), ['u4', 'later']);
    expect(world.requests, 4);
  });

  test('resumed after space is freed, the track downloads again', () async {
    await fillDevice();
    world.full = false;

    manager.resumeAfterNoSpace();
    await downloadsAre(
      manager,
      (s) => s.jobs.length == 5 && s.jobs.every((j) => j.isCompleted),
    );

    expect(manager.pausedForSpace, isFalse);
    expect((await world.row('u0')).filePath, 'u0.m4a');
  });

  _folderTest(() => world);
  _resumeKindTest();

  test('a manager built at the next app start is not paused', () async {
    await fillDevice();
    world.full = false;

    final next = await world.manager();
    await next.enqueueTracks([
      await world.track('after'),
    ], quality: originalQuality);
    await downloadsAre(next, (s) => s.jobs.single.isCompleted);

    expect(next.pausedForSpace, isFalse);
  });

  test('the outcome of a full device is not a network failure', () {
    expect(DownloadOutcome.noSpace.kind, DownloadOutcomeKind.noSpace);
    expect(DownloadOutcome.noSpace, isNot(DownloadOutcome.networkFailure));
  });
}
