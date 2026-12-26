import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/codec_support.dart';
import 'package:frontend/repositories/browse_repository.dart';
import 'package:frontend/services/download/track_downloader.dart';
import 'package:frontend/services/download_manager.dart';
import 'package:frontend/services/local_cover_art_store.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

import '../helpers/no_server_api.dart';
import '../helpers/run_async_until.dart';
import '../helpers/sync_tombstone.dart';
import '../helpers/test_database.dart';
import '../repositories/catalog_seed.dart';

/// Ends every download with [outcome], without a request or a file.
class _ScriptedDownloader extends TrackDownloader {
  _ScriptedDownloader({
    required super.db,
    required super.coverArtStore,
    required super.apiClient,
  }) : super(directoryProvider: () async => _nowhere);

  DownloadOutcome outcome = DownloadOutcome.otherFailure('HTTP 500');

  @override
  Future<DownloadOutcome> download({
    required DownloadJob job,
    required bool Function() generationCheck,
    required void Function(double progress) onProgress,
    required void Function(Future<void> Function() canceller) registerCanceller,
    required void Function() unregisterCanceller,
    bool Function()? isCancelled,
  }) async => outcome;
}

final _nowhere = Directory('/nowhere');

/// The real manager over a library with the tracks b and a of Moth, the single
/// s and the track n of no album. The codec of b cannot be played here.
class _Rig {
  _Rig() {
    addTearDown(manager.dispose);
  }

  static Future<_Rig> create() async {
    final rig = _Rig();
    final seed = CatalogSeed(rig.db);
    await seed.artist(4, 'Ann');
    await seed.album(9, artistId: 4, name: 'Moth');
    await seed.album(12, artistId: 4, single: true);
    for (final (uuid, codec, art) in const [
      ('b', 'alac', 31),
      ('a', 'mp3', null),
    ]) {
      await seed.track(
        uuid,
        artistId: 4,
        albumId: 9,
        albumName: 'Moth',
        codec: codec,
        art: art,
        duration: 200,
      );
    }
    await seed.track('s', artistId: 4, albumId: 12, unknown: const {'album'});
    await seed.track('n', artistId: 4, unknown: const {'album', 'duration'});
    return rig;
  }

  final db = testDatabase();
  final _api = noServerApi();
  late final _covers = LocalCoverArtStore(_nowhere, _api);
  late final downloader = _ScriptedDownloader(
    db: db,
    coverArtStore: _covers,
    apiClient: _api,
  );
  late final manager = DownloadManager(
    db: db,
    coverArtStore: _covers,
    apiClient: _api,
    directoryProvider: () async => _nowhere,
    downloader: downloader,
    isOfflineFn: () => _isPaused,
    codecSupportFn: () =>
        const CodecSupport({AudioCodecFamily.mp3, AudioCodecFamily.aac}),
  );

  /// While true, what is queued waits and can be looked at.
  var _isPaused = true;

  List<DownloadJob> get jobs => manager.state.jobs;

  Future<TrackUI> track(String uuid) async =>
      (await BrowseRepository(db).getTrack(uuid))!;

  /// Downloads [uuids] at [quality] until each has ended, as the downloader is
  /// told to; what is queued afterwards waits.
  Future<void> run(List<String> uuids, {required String quality}) async {
    _isPaused = false;
    await manager.enqueueTracks([
      for (final uuid in uuids) await track(uuid),
    ], quality: quality);
    await turnsUntil(
      () => jobs.every((job) => job.isFailed || job.isCompleted),
      reason: 'the end of $uuids',
    );
    _isPaused = true;
  }

  Future<void> retitle(String uuid, String title, {String? codec}) =>
      (db.update(db.trackmetadata)..where((t) => t.uuidId.equals(uuid))).write(
        TrackmetadataCompanion(
          title: Value(title),
          codec: codec == null ? const Value.absent() : Value(codec),
        ),
      );
}

void main() {
  _factsTests();
  _retryTests();
  _codecTests();
  _noRetryTests();
  _fileTests();
}

void _factsTests() {
  test('a job keeps the album, the cover, the length and the size on the '
      'server of its track, also once it has ended', () async {
    final rig = await _Rig.create();
    await (rig.db.update(rig.db.tracks)..where((t) => t.uuidId.equals('b')))
        .write(const TracksCompanion(masterSizeBytes: Value(9000)));
    rig.downloader.outcome = DownloadOutcome.success(5);
    await rig.run(['b', 's', 'n'], quality: '192');
    expect(
      [
        for (final job in rig.jobs)
          (
            job.uuidId,
            job.isCompleted,
            job.track.album,
            job.track.coverArtId,
            job.track.duration,
            job.track.masterSizeBytes,
          ),
      ],
      const [
        ('b', true, 'Moth', 31, 200.0, 9000),
        ('s', true, null, null, 180.0, null),
        ('n', true, null, null, null, null),
      ],
    );
  });

  test('a job expects the size of the original when its bitrate is not above '
      'the quality, waiting and once it has ended', () async {
    final rig = await _Rig.create();
    await rig.db
        .update(rig.db.tracks)
        .write(const TracksCompanion(masterSizeBytes: Value(3840000)));
    await rig.manager.enqueueTracks([
      await rig.track('a'),
      await rig.track('s'),
    ], quality: '320');
    List<int?> expected() => [for (final job in rig.jobs) job.expectedBytes];
    expect(expected(), [3840000, 3840000]);

    await rig.run(['n'], quality: '320');
    expect(rig.jobs.every((job) => job.isFailed), isTrue);
    expect(expected(), [3840000, 3840000, 3840000]);
  });
}

void _retryTests() {
  test('a failed job is queued again once, however often it is asked for, in '
      'the quality it had, with the track as it is now', () async {
    final rig = await _Rig.create();
    await rig.run(['b', 'a'], quality: '192');
    await rig.retitle('b', 'Noon');
    final answers = await Future.wait([
      rig.manager.retryFailed('b'),
      rig.manager.retryFailed('b'),
    ]);
    expect(answers, [true, true]);
    expect(
      [
        for (final job in rig.jobs)
          (job.uuidId, job.track.title, job.quality, job.isQueued),
      ],
      unorderedEquals([
        ('a', 'Track a', '192', false),
        ('b', 'Noon', '192', true),
      ]),
    );

    final waiting = rig.jobs.singleWhere((job) => job.isQueued);
    expect(await rig.manager.retryFailed('b'), isTrue);
    expect(rig.jobs, hasLength(2));
    expect(rig.jobs, contains(same(waiting)));
  });
}

void _codecTests() {
  test('a job that fell back because of its codec falls back again and keeps '
      'the reason, until the track has a codec that plays', () async {
    final rig = await _Rig.create();
    await rig.run(['b'], quality: 'original');
    expect(await rig.manager.retryFailed('b'), isTrue);
    (String, String?, bool) shown() {
      final DownloadJob(:quality, :unsupportedCodec, :isQueued) =
          rig.jobs.single;
      return (quality, unsupportedCodec, isQueued);
    }

    expect(shown(), ('320', 'ALAC', true));

    rig.manager.cancelQueued('b');
    await rig.run(['b'], quality: 'original');
    await rig.retitle('b', 'Noon', codec: 'mp3');
    expect(await rig.manager.retryFailed('b'), isTrue);
    expect(shown(), ('original', null, true));
  });
}

void _noRetryTests() {
  test('a failed job whose track has left the library stays as it is, and '
      'without a failed job nothing changes', () async {
    final rig = await _Rig.create();
    await rig.run(['b'], quality: '192');
    await rig.manager.enqueueTracks([await rig.track('a')], quality: '192');
    await applySyncTombstone(rig.db, ['b']);
    final jobs = [...rig.jobs];
    var changes = 0;
    rig.manager.addListener(() => changes++);

    expect(await rig.manager.retryFailed('b'), isFalse);
    // One that waits, and one that has no job.
    expect(await rig.manager.retryFailed('a'), isTrue);
    expect(await rig.manager.retryFailed('n'), isTrue);
    expect(rig.jobs, jobs);
    expect(changes, 0);
  });

  test('a failed job that is cleared while its track is read is not queued '
      'again', () async {
    final rig = await _Rig.create();
    await rig.run(['b'], quality: '192');
    final answer = rig.manager.retryFailed('b');
    rig.manager.clearFinished();
    expect(await answer, isTrue);
    expect(rig.jobs, isEmpty);
  });
}

void _fileTests() {
  test('a failed re-download that is tried again keeps the old file until the '
      'new one is there', () async {
    final db = testDatabase();
    final folder = await Directory.systemTemp.createTemp('download_retry_');
    addTearDown(() => folder.delete(recursive: true));
    final old = File(p.join(folder.path, 'tracks', 'old.mp3'));
    await old.create(recursive: true);
    await old.writeAsBytes([9, 9]);
    await CatalogSeed(db).track('a', codec: 'mp3');
    await db
        .update(db.tracks)
        .write(
          TracksCompanion(
            filePath: Value(old.path),
            downloadedQuality: const Value('192'),
          ),
        );
    final second = Completer<http.Response>();
    final answers = [Future.value(http.Response('gone', 404)), second.future];
    final api = testApiClient(
      'http://test',
      MockClient((_) => answers.removeAt(0)),
    );
    final manager = DownloadManager(
      db: db,
      coverArtStore: LocalCoverArtStore(folder, api),
      apiClient: api,
      directoryProvider: () async => folder,
    );
    addTearDown(manager.dispose);
    Future<TrackUI> track() async =>
        (await BrowseRepository(db).getTrack('a'))!;

    await manager.redownloadStale([await track()], fallbackQuality: '320');
    await turnsUntil(
      () => manager.state.jobs.single.isFailed,
      reason: 'the failure',
    );
    expect(await manager.retryFailed('a'), isTrue);
    await turnsUntil(() => answers.isEmpty, reason: 'the second request');
    expect(manager.state.jobs.single.isActive, isTrue);
    expect((await track()).filePath, old.path);
    expect(old.readAsBytesSync(), [9, 9]);

    second.complete(http.Response.bytes([1, 2, 3], 200));
    await turnsUntil(
      () => manager.state.jobs.single.isCompleted,
      reason: 'the new file',
    );
    final path = (await track()).filePath!;
    expect(path, isNot(old.path));
    expect(File(path).readAsBytesSync(), [1, 2, 3]);
    expect(old.existsSync(), isFalse);
  });
}
