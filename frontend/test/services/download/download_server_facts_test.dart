import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/services/download/download_queue.dart';
import 'package:frontend/services/download/track_downloader.dart';
import 'package:frontend/services/local_cover_art_store.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../../helpers/library_seed.dart';
import '../../helpers/test_database.dart';

void main() {
  test('a download records its own size and leaves the size and the bit depth '
      'of the file on the server', () async {
    final db = testDatabase();
    await seedLibrary(db, const [
      SeedTrack(uuid: 'a', title: 'Noon', artistId: 7, artist: 'The Band'),
    ]);
    await db
        .update(db.tracks)
        .write(
          const TracksCompanion(
            masterSizeBytes: Value(9000),
            bitDepth: Value(24),
          ),
        );
    final directory = await Directory.systemTemp.createTemp('server_facts_');
    addTearDown(() => directory.delete(recursive: true));
    final api = testApiClient(
      'http://test',
      MockClient((_) async => http.Response.bytes([1, 2, 3, 4, 5], 200)),
    );
    final downloader = TrackDownloader(
      db: db,
      coverArtStore: await LocalCoverArtStore.create(
        directoryProvider: () async => directory,
        apiClient: api,
      ),
      directoryProvider: () async => directory,
      apiClient: api,
    );

    await downloader.download(
      job: DownloadJob(
        uuidId: 'a',
        title: 'Noon',
        artist: 'The Band',
        quality: '128',
        status: const Queued(),
      ),
      generationCheck: () => true,
      onProgress: (_) {},
      registerCanceller: (_) {},
      unregisterCanceller: () {},
    );

    final row = await db.select(db.tracks).getSingle();
    expect(row.fileSizeBytes, 5);
    expect((row.masterSizeBytes, row.bitDepth), (9000, 24));
  });
}
