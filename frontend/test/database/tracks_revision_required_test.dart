// A track row in the app always has a revision. The server never sends a
// track without one and every writer of the tracks table gives one, so the
// column is required: a row without a revision is refused by the database,
// and each writer leaves a row that has one.
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/tracks_api.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/dto/client_track_dto.dart';
import 'package:frontend/repositories/queue_repository.dart';
import 'package:frontend/services/sync_service.dart';

import '../helpers/owned_file_cleanup_rows.dart';
import '../helpers/server_binding.dart';
import '../helpers/test_database.dart';

ClientTrackDto _dto(String uuid, int revision) => ClientTrackDto.fromJson({
  'uuid_id': uuid,
  'metadata': {
    'duration': 1.0,
    'bitrate_kbps': 128.0,
    'sample_rate_hz': 44100,
    'channels': 2,
    'has_album_art': false,
  },
  'created_at': 1,
  'last_updated': 1,
  'revision': revision,
});

Future<int?> _revisionOf(AppDatabase db, String uuid) async {
  final rows = await db
      .customSelect(
        'SELECT revision FROM tracks WHERE uuid_id = ?',
        variables: [Variable.withString(uuid)],
      )
      .get();
  expect(rows, hasLength(1));
  return rows.single.data['revision'] as int?;
}

/// The server's answers for one track, in order; any other call fails.
class _TracksApi extends Fake implements TracksApi {
  _TracksApi(this._answers);

  final List<ClientTrackDto> _answers;
  final requested = <String>[];

  @override
  Future<ClientTrackDto> getTrack(String uuidId) async {
    requested.add(uuidId);
    if (_answers.isEmpty) fail('unexpected getTrack($uuidId)');
    return _answers.removeAt(0);
  }
}

void main() {
  late AppDatabase db;

  setUp(() => db = testDatabase());

  test('a track row without a revision is refused', () async {
    await expectLater(
      db.customStatement(
        'INSERT INTO tracks (uuid_id, created_at, last_updated) '
        "VALUES ('u1', 1, 1)",
      ),
      throwsA(anything),
    );
    await expectLater(
      db
          .into(db.tracks)
          .insert(
            TracksCompanion(
              uuidId: const Value('u2'),
              createdAt: const Value(1),
              lastUpdated: const Value(1),
            ),
          ),
      throwsA(anything),
    );
    expect(await db.select(db.tracks).get(), isEmpty);
  });

  test('the schema snapshot declares the revision column as required', () {
    final snapshot =
        jsonDecode(
              File(
                'drift_schemas/default/drift_schema_v1.json',
              ).readAsStringSync(),
            )
            as Map<String, dynamic>;
    final tracks = (snapshot['entities'] as List)
        .cast<Map<String, dynamic>>()
        .firstWhere(
          (e) =>
              e['type'] == 'table' &&
              (e['data'] as Map<String, dynamic>)['name'] == 'tracks',
        );
    final revision =
        ((tracks['data'] as Map<String, dynamic>)['columns'] as List)
            .cast<Map<String, dynamic>>()
            .firstWhere((c) => c['name'] == 'revision');
    expect(revision['nullable'], isFalse);
  });

  test('the sync upsert gives the revision on insert and on update', () async {
    final token = await seedTestBinding(db);
    final tracksApi = _TracksApi([_dto('u1', 3), _dto('u1', 5)]);
    final sync = SyncService(
      db: db,
      api: tracksApi,
      queueRepository: QueueRepository(db),
      bindingToken: token,
      ownedFileCleanup: cleanupDeletingNothing(db),
    );

    await sync.refetchAndApplyTrack('u1');
    expect(await _revisionOf(db, 'u1'), 3);

    await sync.refetchAndApplyTrack('u1');
    expect(await _revisionOf(db, 'u1'), 5);
    expect(tracksApi.requested, ['u1', 'u1']);
  });

  test('raising a revision never leaves a row without one', () async {
    await db.into(db.tracks).insert(tracksCompanionFromDto(_dto('u1', 3)));

    await db.updateTrackRevision('u1', 4);
    expect(await _revisionOf(db, 'u1'), 4);

    await db.recordOwnEditRevision('u1', 6, currentAsOf: null);
    expect(await _revisionOf(db, 'u1'), 6);

    await db.recordOwnEditRevision('u1', 2, currentAsOf: 4);
    expect(await _revisionOf(db, 'u1'), 6);
  });

  test('clearing the download columns leaves the revision', () async {
    await db.into(db.tracks).insert(tracksCompanionFromDto(_dto('u1', 3)));
    await (db.update(
      db.tracks,
    )..where((t) => t.uuidId.equals('u1'))).write(clearedDownloadColumns);
    expect(await _revisionOf(db, 'u1'), 3);
  });
}
