import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/downloads_usage.dart';
import 'package:frontend/repositories/browse_repository.dart';
import 'package:frontend/services/download_manager.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/local_cover_art_store.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../helpers/run_async_until.dart';
import '../helpers/test_container.dart';
import '../helpers/test_database.dart';
import '../repositories/catalog_seed.dart';

late AppDatabase _db;
late CatalogSeed _seed;

void main() {
  setUp(() async {
    _db = testDatabase();
    _seed = CatalogSeed(_db);
    await _seed.artist(1, 'Ann');
  });

  _roomTests();
  _qualityTests();
  _liveTests();
}

/// Adds a track for each of [downloads], with its size and its quality.
Future<void> _downloaded(
  List<(int? bytes, String? quality)> downloads, {
  String named = 'kept',
  bool damaged = false,
}) async {
  for (final (n, (bytes, quality)) in downloads.indexed) {
    await _seed.track(
      '$named-$n',
      artistId: 1,
      downloaded: true,
      damaged: damaged,
      fileSize: bytes,
      quality: quality,
    );
  }
}

DownloadsUsage _usage(int trackCount, int? bytes, String? quality) =>
    DownloadsUsage(trackCount: trackCount, bytes: bytes, quality: quality);

Future<DownloadsUsage> _read() => _db.watchDownloadedStats().first;

void _roomTests() {
  test('no room is taken without a download that plays, and the size of its '
      'file by the first', () async {
    await _seed.track('streamed', artistId: 1);
    await _downloaded([(9000, '192')], named: 'broken', damaged: true);
    expect(await _read(), _usage(0, 0, null));

    await _downloaded([(700, '320')]);
    expect(await _read(), _usage(1, 700, '320'));
  });

  test('a damaged download is not counted among 70, whatever is known of '
      'it', () async {
    await _downloaded(List.filled(70, (100, '192')));
    await _downloaded(
      [(9000, '192'), (null, 'original'), (50, null)],
      named: 'broken',
      damaged: true,
    );

    expect(await _read(), _usage(70, 7000, '192'));
  });

  test('one file of unknown size leaves the room of all unknown', () async {
    await _downloaded([(700, '192'), (null, '192'), (300, '192')]);

    expect(await _read(), _usage(3, null, '192'));
  });
}

void _qualityTests() {
  for (final (name, qualities, quality) in const [
    ('all in Original', ['original', 'original'], 'original'),
    ('in two qualities', ['192', '192', 'original'], null),
    ('one in a quality that is not known', ['192', null, '192'], null),
  ]) {
    test('the quality of downloads $name is $quality', () async {
      await _downloaded([for (final each in qualities) (100, each)]);

      expect((await _read()).quality, quality);
    });
  }
}

void _liveTests() {
  test('the usage follows each finished and each deleted download', () async {
    final manager = await _manager({'a': 5, 'b': 3});
    final container = testContainer(db: _db);
    Future<void> showsAfter(
      Future<void> Function() change,
      DownloadsUsage usage,
    ) => waitForEmission<DownloadsUsage?>(
      subscribe: (onValue) => container
          .listen(
            downloadedStatsProvider,
            (_, read) => onValue(read.value),
            fireImmediately: true,
          )
          .close,
      matches: (shown) => shown == usage,
      trigger: change,
    );
    Future<void> download(String uuid, String quality) async {
      final track = await BrowseRepository(_db).getTrack(uuid);
      await manager.enqueueTracksAtQuality([track!], quality: quality);
    }

    await showsAfter(() => download('a', '192'), _usage(1, 5, '192'));
    await showsAfter(() => download('b', 'original'), _usage(2, 8, null));
    await showsAfter(
      () => manager.deleteDownload('a'),
      _usage(1, 3, 'original'),
    );
    await showsAfter(() => manager.deleteDownload('b'), _usage(0, 0, null));
  });
}

/// A download manager whose server has a file of each size of [files], by the
/// track.
Future<DownloadManager> _manager(Map<String, int> files) async {
  for (final uuid in files.keys) {
    await _seed.track(uuid, artistId: 1);
  }
  final directory = await Directory.systemTemp.createTemp('downloaded_stats_');
  addTearDown(() => directory.delete(recursive: true));
  final api = testApiClient(
    'http://test',
    MockClient((request) async {
      final uuid = files.keys.firstWhere(request.url.pathSegments.contains);
      return http.Response.bytes(List.filled(files[uuid]!, 1), 200);
    }),
  );
  final manager = DownloadManager(
    db: _db,
    coverArtStore: await LocalCoverArtStore.create(
      directoryProvider: () async => directory,
      apiClient: api,
    ),
    directoryProvider: () async => directory,
    apiClient: api,
  );
  addTearDown(manager.dispose);
  return manager;
}
