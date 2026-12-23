// The size and the bit depth of a track's file on the server arrive with the
// catalog sync. The server sends a track again when only one of them changed:
// the entry has a new number in the change stream, the track keeps its own
// revision.
import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/tracks_api.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../helpers/edit_outbox_harness.dart';
import '../helpers/server_binding.dart';
import '../helpers/test_database.dart';
import '../helpers/test_sync_service.dart';

/// A track at [revision] whose entry has the number [entry] in the change
/// stream.
Map<String, Object?> _upsert(
  String uuid, {
  required int entry,
  int revision = 1,
  required int? size,
  required int? bitDepth,
}) => {
  'type': 'upsert',
  'revision': entry,
  'uuid_id': uuid,
  'track': {
    'uuid_id': uuid,
    'created_at': 1,
    'last_updated': 1,
    'revision': revision,
    'master_size': size,
    'bits_per_sample': bitDepth,
    'metadata': {
      'title': 'title-$uuid',
      'artist': 'The Band',
      'artist_id': 7,
      'has_album_art': false,
    },
  },
};

/// One sync of the session [token] that is answered with [entries].
Future<void> _sync(
  AppDatabase db,
  String token,
  List<Map<String, Object?>> entries,
) => testSyncService(
  db,
  TracksApi(
    api: testApiClient(
      'http://test',
      MockClient(
        (_) async => http.Response(
          jsonEncode({
            'changes': entries,
            'nextCursor': null,
            'latestRevision': entries.last['revision'],
          }),
          200,
          headers: {'content-type': 'application/json'},
        ),
      ),
    ),
  ),
  token,
).syncChanges();

Future<Track> _row(AppDatabase db, String uuid) =>
    (db.select(db.tracks)..where((t) => t.uuidId.equals(uuid))).getSingle();

Future<TrackUI> _shown(AppDatabase db, String uuid) async =>
    TrackUI.fromQueryRow((await db.getTrackByUuid(uuid)).single);

void _firstArrival() => group('a sync', () {
  test('gives each track its size and bit depth, and keeps null', () async {
    final db = testDatabase();
    final token = await seedTestBinding(db);

    await _sync(db, token, [
      _upsert('c', entry: 1, size: 5000000000, bitDepth: 24),
      _upsert('b', entry: 2, size: 512, bitDepth: null),
      _upsert('a', entry: 3, size: null, bitDepth: 16),
    ]);

    for (final (uuid, size, bitDepth) in [
      ('c', 5000000000, 24),
      ('b', 512, null),
      ('a', null, 16),
    ]) {
      final row = await _row(db, uuid);
      expect((row.masterSizeBytes, row.bitDepth), (size, bitDepth));
      final shown = await _shown(db, uuid);
      expect((shown.masterSizeBytes, shown.bitDepth), (size, bitDepth));
    }
  });
});

void _laterArrival() => group('a track that arrives again', () {
  for (final (what, size, bitDepth) in [
    ('a new size', 2000, 16),
    ('a new bit depth', 1000, 24),
    ('a size that is not known any more', null, 16),
    ('a bit depth that is not known any more', 1000, null),
  ]) {
    test('with only $what gets it, and its download stays current', () async {
      final db = testDatabase();
      final token = await seedTestBinding(db);
      await _sync(db, token, [
        _upsert('a', entry: 5, revision: 5, size: 1000, bitDepth: 16),
      ]);
      await (db.update(db.tracks)..where((t) => t.uuidId.equals('a'))).write(
        const TracksCompanion(
          filePath: Value('/downloads/a.m4a'),
          fileSizeBytes: Value(700),
          downloadedAtRevision: Value(5),
        ),
      );

      await _sync(db, token, [
        _upsert('a', entry: 9, revision: 5, size: size, bitDepth: bitDepth),
      ]);

      final track = await _shown(db, 'a');
      expect((track.masterSizeBytes, track.bitDepth), (size, bitDepth));
      expect(track.fileSizeBytes, 700);
      expect(track.isDownloaded, isTrue);
      expect(track.isStaleDownload, isFalse);
    });
  }
});

void _waitingEdits() => group('a new size', () {
  test('leaves the waiting edits as they were made', () async {
    final db = testDatabase();
    final token = await seedTestBinding(db);
    await _sync(db, token, [
      _upsert('s', entry: 1, size: null, bitDepth: 16),
      _upsert('c', entry: 2, size: null, bitDepth: 16),
    ]);
    final outbox = EditOutboxHarness(db);
    await outbox.editTrack('s', {'title': 'Mine'});
    final batchId = await outbox.editAll(theBand, ['c'], {'genre': 'Jazz'});

    await _sync(db, token, [
      _upsert('s', entry: 8, size: 2000, bitDepth: 16),
      _upsert('c', entry: 9, size: 3000, bitDepth: 16),
    ]);

    expect((await _row(db, 's')).masterSizeBytes, 2000);
    expect((await _row(db, 'c')).masterSizeBytes, 3000);
    final [single, batch] = await outbox.entries();
    expect(single.uuidId, 's');
    expect(single.values, {'title': 'Mine'});
    expect(single.baseRevision, 1);
    expect(single.status, PendingEditStatus.pending);
    expect(batch.batchId, batchId);
    expect(batch.values, {'genre': 'Jazz'});
    expect(batch.status, PendingEditStatus.pending);
    final inBatch = await db.select(db.pendingBatchTracks).getSingle();
    expect((inBatch.uuidId, inBatch.baseRevision), ('c', 1));
  });
});

void main() {
  _firstArrival();
  _laterArrival();
  _waitingEdits();
}
