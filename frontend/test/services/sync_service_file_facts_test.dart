// The size and the bit depth of a track's file on the server arrive with the
// catalog sync. The server sends a track again when only one of them changed:
// the entry has a new number in the change stream, the track keeps its own
// revision.
import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/ui/track_ui.dart';

import '../helpers/edit_outbox_harness.dart';
import '../helpers/server_binding.dart';
import '../helpers/stamped_server.dart';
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
  int? fileVersion,
}) => {
  'type': 'upsert',
  'revision': entry,
  'uuid_id': uuid,
  'track': trackJson(
    uuid,
    revision: revision,
    masterSize: size,
    bitDepth: bitDepth,
    fileVersion: fileVersion,
  ),
};

Future<Track> _row(AppDatabase db, String uuid) =>
    (db.select(db.tracks)..where((t) => t.uuidId.equals(uuid))).getSingle();

Future<TrackUI> _shown(AppDatabase db, String uuid) async =>
    TrackUI.fromQueryRow((await db.getTrackByUuid(uuid)).single);

void _fileVersions() {
  test('a sync brings the version of each file, and only a higher one told '
      'outside a sync is news', () async {
    final db = testDatabase();
    final token = await seedTestBinding(db);
    Future<List<int?>> versions() async => [
      for (final uuid in ['b', 'a']) (await _row(db, uuid)).fileVersion,
    ];
    await syncEntries(db, token, [
      _upsert('b', entry: 1, size: 1, bitDepth: 16, fileVersion: 4),
      _upsert('a', entry: 2, size: 1, bitDepth: 16, fileVersion: 4),
    ]);
    expect(await versions(), [4, 4]);

    expect(await db.raiseServerFile('a', (version: 3, codec: null)), isFalse);
    expect(await db.raiseServerFile('a', (version: 4, codec: null)), isFalse);
    expect(await versions(), [4, 4]);
    expect(await db.raiseServerFile('a', (version: 5, codec: null)), isTrue);
    expect(await versions(), [4, 5]);

    await syncEntries(db, token, [
      _upsert('b', entry: 3, size: 1, bitDepth: 16, fileVersion: 6),
    ]);
    expect(await versions(), [6, 5]);
  });
}

void _fileCodecs() {
  test('a newer file told outside a sync brings its codec with its version, an '
      'older one neither', () async {
    final db = testDatabase();
    final token = await seedTestBinding(db);
    await syncEntries(db, token, [
      _upsert('b', entry: 1, size: 1, bitDepth: 16, fileVersion: 4),
      _upsert('a', entry: 2, size: 1, bitDepth: 16, fileVersion: 4),
    ]);
    expect(await db.serverFileOf('a'), (version: 4, codec: null));

    await db.raiseServerFile('a', (version: 5, codec: 'alac'));
    expect(await db.serverFileOf('a'), (version: 5, codec: 'alac'));
    expect(await db.serverFileOf('b'), (version: 4, codec: null));

    await db.raiseServerFile('a', (version: 5, codec: 'flac'));
    await db.raiseServerFile('a', (version: 4, codec: 'flac'));
    expect(await db.serverFileOf('a'), (version: 5, codec: 'alac'));
    await db.raiseServerFile('a', (version: 6, codec: null));
    expect(await db.serverFileOf('a'), (version: 6, codec: null));
    expect(await db.serverFileOf('gone'), isNull);
  });
}

void _firstArrival() => group('a sync', () {
  test('gives each track its size and bit depth, and keeps null', () async {
    final db = testDatabase();
    final token = await seedTestBinding(db);

    await syncEntries(db, token, [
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
      await syncEntries(db, token, [
        _upsert('a', entry: 5, revision: 5, size: 1000, bitDepth: 16),
      ]);
      await (db.update(db.tracks)..where((t) => t.uuidId.equals('a'))).write(
        const TracksCompanion(
          filePath: Value('/downloads/a.m4a'),
          fileSizeBytes: Value(700),
          downloadedAtRevision: Value(5),
        ),
      );

      await syncEntries(db, token, [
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
    await syncEntries(db, token, [
      _upsert('s', entry: 1, size: null, bitDepth: 16),
      _upsert('c', entry: 2, size: null, bitDepth: 16),
    ]);
    final outbox = EditOutboxHarness(db);
    await outbox.editTrack('s', {'title': 'Mine'});
    final batchId = await outbox.editAll(theBand, ['c'], {'genre': 'Jazz'});

    await syncEntries(db, token, [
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
  _fileVersions();
  _fileCodecs();
  _firstArrival();
  _laterArrival();
  _waitingEdits();
}
