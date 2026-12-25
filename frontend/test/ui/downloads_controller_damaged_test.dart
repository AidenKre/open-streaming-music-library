// DownloadsController's damaged-download input.
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:frontend/database/database.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/download_manager.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/local_cover_art_store.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:frontend/ui/downloads_controller.dart';
import '../helpers/no_server_api.dart';
import '../helpers/test_database.dart';

void main() {
  late AppDatabase db;
  late Directory tempDir;
  late DownloadManager manager;
  late ProviderContainer c;

  setUp(() async {
    db = testDatabase(closeAtEnd: false);
    tempDir = await Directory.systemTemp.createTemp('dl-controller-damaged');
    manager = DownloadManager(
      db: db,
      coverArtStore: await LocalCoverArtStore.create(
        directoryProvider: () async => tempDir,
        apiClient: noServerApi(),
      ),
      apiClient: noServerApi(),
      directoryProvider: () async => tempDir,
      isOfflineFn: () => true, // jobs stay queued, observable
    );
    c = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(db),
        downloadManagerProvider.overrideWithValue(manager),
        downloadQualityProvider.overrideWithValue('256'),
      ],
    );
    await db
        .into(db.tracks)
        .insert(
          TracksCompanion.insert(
            uuidId: 'a',
            createdAt: 0,
            lastUpdated: 0,
            revision: 1,
          ),
        );
  });

  tearDown(() async {
    c.dispose();
    manager.dispose();
    await db.close();
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  // An earlier mark moved the path off file_path ([legacy]); a mark now
  // keeps the download and its quality.
  TrackUI damagedTrack(
    String path, {
    bool legacy = false,
    String? downloadedQuality,
  }) => TrackUI(
    uuidId: 'a',
    createdAt: 0,
    lastUpdated: 0,
    revision: 1,
    duration: 1,
    bitrateKbps: null,
    sampleRateHz: null,
    channels: null,
    hasAlbumArt: false,
    filePath: legacy ? null : path,
    downloadedQuality: downloadedQuality,
    damagedFilePath: path,
  );

  test('redownloadDamaged queues a download at the default quality when '
      'the original is unknown', () async {
    await c.read(downloadsControlsProvider).redownloadDamaged([
      damagedTrack('/dl/a', legacy: true),
    ]);
    final jobs = manager.state.jobs;
    expect(jobs.map((j) => (j.uuidId, j.quality, j.isQueued)), [
      ('a', '256', true),
    ]);
  });

  test('redownloadDamaged re-downloads at the original quality and replaces '
      'the kept file only once the new one is in', () async {
    final file = File('${tempDir.path}/a.bad')..writeAsBytesSync([9]);
    await c.read(downloadsControlsProvider).redownloadDamaged([
      damagedTrack(file.path, downloadedQuality: 'original'),
    ]);
    final jobs = manager.state.jobs;
    expect(
      jobs.map((j) => (j.uuidId, j.quality, j.isQueued, j.replacesFilePath)),
      [('a', 'original', true, file.path)],
    );
  });

  // The manager's count of tracks it could not queue reaches the view,
  // which reports it.
  test(
    'redownloadDamaged returns how many tracks could not be queued',
    () async {
      final ok = await c.read(downloadsControlsProvider).redownloadDamaged([
        damagedTrack('/dl/a', legacy: true),
      ]);
      expect(ok, (failed: 0, total: 1));

      final flaky = _FailingDownloadManager(
        db: db,
        coverArtStore: await LocalCoverArtStore.create(
          directoryProvider: () async => tempDir,
          apiClient: noServerApi(),
        ),
        apiClient: noServerApi(),
        directoryProvider: () async => tempDir,
        isOfflineFn: () => true,
      );
      addTearDown(flaky.dispose);
      final failing = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(db),
          downloadManagerProvider.overrideWithValue(flaky),
          downloadQualityProvider.overrideWithValue('256'),
        ],
      );
      addTearDown(failing.dispose);
      final result = await failing
          .read(downloadsControlsProvider)
          .redownloadDamaged([damagedTrack('/dl/a', legacy: true)]);
      expect(result, (failed: 1, total: 1));
    },
  );

  test('a plain Download of a damaged track replaces it (it is not "already '
      'downloaded"), at the quality it was downloaded at', () async {
    final file = File('${tempDir.path}/a.bad')..writeAsBytesSync([9]);
    await manager.enqueueTracks([
      damagedTrack(file.path, downloadedQuality: 'original'),
    ], quality: '256');
    expect(
      manager.state.jobs.map((j) => (j.uuidId, j.replacesFilePath, j.quality)),
      [('a', file.path, 'original')],
    );
  });

  test('an explicit "Download at" quality wins over the stored one', () async {
    final file = File('${tempDir.path}/a.bad')..writeAsBytesSync([9]);
    await manager.enqueueTracksAtQuality([
      damagedTrack(file.path, downloadedQuality: 'original'),
    ], quality: '128');
    expect(manager.state.jobs.map((j) => j.quality), ['128']);
  });

  test('deleteDamaged removes the kept file and the mark', () async {
    // Under the downloads root: only files there are the app's to delete.
    final file = File('${tempDir.path}/tracks/a.bad')
      ..createSync(recursive: true)
      ..writeAsBytesSync([9]);
    await (db.update(db.tracks)..where((t) => t.uuidId.equals('a'))).write(
      TracksCompanion(damagedFilePath: Value(file.path)),
    );
    await c.read(downloadsControlsProvider).deleteDamaged('a');
    expect(file.existsSync(), isFalse);
    final row = await (db.select(
      db.tracks,
    )..where((t) => t.uuidId.equals('a'))).getSingle();
    expect(row.damagedFilePath, isNull);
  });
}

/// Every enqueue throws (a local fault while queueing).
class _FailingDownloadManager extends DownloadManager {
  _FailingDownloadManager({
    required super.apiClient,
    required super.db,
    required super.coverArtStore,
    required super.directoryProvider,
    required super.isOfflineFn,
  });

  @override
  Future<DownloadResult> enqueueTracksAtQuality(
    List<TrackUI> tracks, {
    required String quality,
    bool force = false,
  }) async => throw StateError('enqueue failed');
}
