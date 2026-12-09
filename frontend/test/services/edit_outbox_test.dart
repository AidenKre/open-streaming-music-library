import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show Variable;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/server_identity_api.dart';
import 'package:frontend/api/tracks_api.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/background/backoff_schedule.dart';
import 'package:frontend/services/background/single_flight_runner.dart';
import 'package:frontend/services/edit_outbox.dart';
import 'package:frontend/services/server_binding_gate.dart';
import 'package:frontend/services/storage/owned_file_cleanup_providers.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/server_binding.dart';
import '../helpers/stamped_server.dart' show seedTrackRow;
import '../helpers/test_container.dart';
import '../helpers/test_database.dart';

/// Counts calls to the (small, cheap, but redundant-when-batched)
/// parent-FTS rebuild so a test can assert it runs once per batch, not
/// once per row.
class _CountingDb extends AppDatabase {
  _CountingDb() : super(NativeDatabase.memory());
  int parentFtsRebuilds = 0;

  @override
  Future<void> rebuildParentFtsIndexes() {
    parentFtsRebuilds++;
    return super.rebuildParentFtsIndexes();
  }
}

final _patchCalls = <({String method, Map<String, dynamic> body})>[];

/// The track each single-track GET asked for, in order.
final _getCalls = <String>[];

Future<void> _seedTrack(
  AppDatabase db, {
  String uuid = 'u1',
  String title = 'Old',
  String artist = 'OldA',
  String album = 'OldAlb',
  int revision = 5,
}) async {
  await db.customStatement(
    'INSERT INTO tracks (uuid_id, created_at, last_updated, revision) '
    'VALUES (?, 0, 0, ?)',
    [uuid, revision],
  );
  await db.customStatement(
    'INSERT INTO trackmetadata (uuid_id, title, artist, album, duration, '
    'bitrate_kbps, sample_rate_hz, channels, has_album_art) '
    'VALUES (?, ?, ?, ?, 1, 1, 1, 2, 0)',
    [uuid, title, artist, album],
  );
  final rowid =
      (await db
              .customSelect(
                'SELECT rowid AS r FROM trackmetadata WHERE uuid_id = ?',
                variables: [Variable.withString(uuid)],
              )
              .getSingle())
          .read<int>('r');
  await db.customStatement(
    'INSERT INTO fts_tracks(rowid, title, artist_name, album_name) '
    'VALUES (?, ?, ?, ?)',
    [rowid, title, artist, album],
  );
}

/// An in-memory database with a live session binding: the outbox's
/// take-server refetch is a fenced write and no-ops without one.
Future<AppDatabase> _boundDb() async {
  final db = testDatabase();
  await seedTestBinding(db);
  return db;
}

ProviderContainer _container(
  AppDatabase db, {
  bool offline = false,
  Future<http.Response> Function(Map<String, dynamic> body)? onPatch,
  Future<http.Response> Function(String uuidId)? onGetTrack,
  ServerBindingGate? gate,
  http.Client? transport,
  List<Override> overrides = const [],
}) {
  assert((onPatch == null) != (transport == null));
  _patchCalls.clear();
  _getCalls.clear();
  final api = testApiClient(
    'http://localhost:8000',
    transport ??
        MockClient((req) async {
          if (req.method == 'PATCH') {
            final body = jsonDecode(req.body) as Map<String, dynamic>;
            _patchCalls.add((method: req.method, body: body));
            return onPatch!(body);
          }
          // GET /tracks/{uuid} — single-track refetch (resolveTakeServer / gone).
          final segs = req.url.pathSegments;
          if (req.method == 'GET' &&
              segs.length == 2 &&
              segs.first == 'tracks') {
            _getCalls.add(segs[1]);
            return onGetTrack?.call(segs[1]) ?? http.Response('', 404);
          }
          // GET /changes (legacy fallback) → empty page.
          return http.Response(
            jsonEncode({
              'changes': <dynamic>[],
              'latestRevision': 0,
              'nextCursor': null,
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }),
  );
  return testContainer(
    db: db,
    api: api,
    gate: gate,
    offline: offline,
    overrides: [
      if (gate == null) autoVerifiedGateOverride(),
      tracksApiProvider.overrideWithValue(TracksApi(api: api)),
      ...overrides,
    ],
  );
}

/// A transport that sends nothing: each request is recorded in [sent], then
/// fails.
MockClient _failOnSend(List<String> sent) => MockClient((req) async {
  sent.add('${req.method} ${req.url.path}');
  throw StateError('nothing may be sent here: ${req.method} ${req.url}');
});

/// The owned-file cleanup runner, recording each request and running no
/// pass.
class _RecordingCleanupRunner extends SingleFlightRunner {
  _RecordingCleanupRunner()
    : super(
        name: 'owned-file-cleanup',
        pass: (_) async => const PassDone(),
        backoff: BackoffSchedule(jitter: 0),
      );
  final requests = <String>[];

  @override
  void request(String reason, {bool bypassBackoff = false}) =>
      requests.add(reason);
}

/// A real binding gate whose probe records its entry and holds its answer
/// until the test gives it, and which signals each wait for a verified
/// connection as it begins.
class _HeldGate extends ServerBindingGate {
  factory _HeldGate(AppDatabase db) =>
      _HeldGate._(db, Completer<void>(), Completer<ServerIdentity>());

  _HeldGate._(AppDatabase db, this.probeEntered, this.probeAnswer)
    : super(
        repository: ServerBindingRepository(db),
        signedInUserId: testUserId,
        probe: ({required String baseUrl, required bool reportOffline}) {
          if (!probeEntered.isCompleted) probeEntered.complete();
          return probeAnswer.future;
        },
        backoff: BackoffSchedule(jitter: 0),
        timer: (d, f) => Timer(const Duration(days: 1), f),
      );

  final Completer<void> probeEntered;
  final Completer<ServerIdentity> probeAnswer;
  final awaitEntered = Completer<void>();

  @override
  Future<String> awaitVerified() {
    if (!awaitEntered.isCompleted) awaitEntered.complete();
    return super.awaitVerified();
  }

  /// Disposes the gate, then releases a probe still held.
  void release() {
    dispose();
    if (probeEntered.isCompleted && !probeAnswer.isCompleted) {
      probeAnswer.completeError(StateError('the test ended'));
    }
  }
}

http.Response _ok() => http.Response(
  jsonEncode({'uuid_id': 'u1', 'revision': 6, 'master_written': false}),
  200,
  headers: {'content-type': 'application/json'},
);

/// A single-track GET payload (the `ClientTrack` shape) for refetch mocks.
http.Response _trackResponse({
  String uuid = 'u1',
  String? title = 'Server',
  String? artist = 'ServerA',
  String? album = 'ServerAlb',
  int revision = 9,
}) => http.Response(
  jsonEncode({
    'uuid_id': uuid,
    'created_at': 0,
    'last_updated': 0,
    'revision': revision,
    'metadata': {
      'title': title,
      'artist': artist,
      'album': album,
      'duration': 1,
      'bitrate_kbps': 1,
      'sample_rate_hz': 1,
      'channels': 2,
      'has_album_art': false,
    },
  }),
  200,
  headers: {'content-type': 'application/json'},
);

http.Response _conflict(int current) => http.Response(
  jsonEncode({
    'detail': {'error': 'revision_conflict', 'current_revision': current},
  }),
  409,
  headers: {'content-type': 'application/json'},
);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
    'enqueue coalesces values, escalates write mode, keeps first base',
    () async {
      final db = await _boundDb();
      await seedTrackRow(db, 'u1', revision: 5);
      final sent = <String>[];
      final outbox = _container(
        db,
        transport: _failOnSend(sent),
      ).read(editOutboxProvider);

      await outbox.enqueue(
        uuidId: 'u1',
        edit: const MetadataEdit.empty().set('title', 'A'),
        writeMode: EditWriteMode.dbOnly,
        baseRevision: 5,
      );
      await outbox.enqueue(
        uuidId: 'u1',
        edit: const MetadataEdit.empty().set('artist', 'B'),
        writeMode: EditWriteMode.dbAndMaster,
        baseRevision: 99, // a later sync must NOT move the captured base
      );

      final row = await (db.select(db.pendingEdits)).getSingle();
      final values = jsonDecode(row.valuesJson) as Map<String, dynamic>;
      expect(values, {'title': 'A', 'artist': 'B'});
      expect(row.writeMode, 'db_and_master'); // escalated, never downgrades
      expect(row.baseRevision, 5); // first base of the batch

      // Optimistic local write applied to the denormalized columns.
      final meta = await db
          .customSelect(
            "SELECT title, artist FROM trackmetadata WHERE uuid_id='u1'",
          )
          .getSingle();
      expect(meta.read<String>('title'), 'A');
      expect(meta.read<String>('artist'), 'B');
      expect(sent, isEmpty, reason: 'an enqueue sends nothing');
    },
  );

  test(
    'flush 200 sends base_revision + write_mode then deletes the row',
    () async {
      final db = await _boundDb();
      await seedTrackRow(db, 'u1', revision: 5);
      final outbox = _container(
        db,
        onPatch: (_) async => _ok(),
      ).read(editOutboxProvider);

      await outbox.enqueue(
        uuidId: 'u1',
        edit: const MetadataEdit.empty().set('title', 'A'),
        writeMode: EditWriteMode.dbOnly,
        baseRevision: 5,
      );
      await outbox.flush();

      expect(_patchCalls.single.method, 'PATCH');
      expect(_patchCalls.single.body['base_revision'], 5);
      expect(_patchCalls.single.body['write_mode'], 'db_only');
      expect(_patchCalls.single.body['title'], 'A');
      expect(await db.select(db.pendingEdits).get(), isEmpty);
    },
  );

  test('flush 409 marks the row conflicted with the server revision', () async {
    final db = await _boundDb();
    await seedTrackRow(db, 'u1', revision: 5);
    final outbox = _container(
      db,
      onPatch: (_) async => _conflict(9),
    ).read(editOutboxProvider);

    await outbox.enqueue(
      uuidId: 'u1',
      edit: const MetadataEdit.empty().set('title', 'A'),
      writeMode: EditWriteMode.dbOnly,
      baseRevision: 5,
    );
    await outbox.flush();

    final row = await db.select(db.pendingEdits).getSingle();
    expect(row.status, 'conflicted');
    expect(row.serverRevision, 9);
  });

  test(
    'flush 404 marks the row rejected until dismissed (track gone)',
    () async {
      final db = await _boundDb();
      await seedTrackRow(db, 'u1', revision: 5);
      final outbox = _container(
        db,
        onPatch: (_) async => http.Response('', 404),
      ).read(editOutboxProvider);

      await outbox.enqueue(
        uuidId: 'u1',
        edit: const MetadataEdit.empty().set('title', 'A'),
        writeMode: EditWriteMode.dbOnly,
        baseRevision: 5,
      );
      await outbox.flush();

      // The edit didn't land — it stays visible as a rejection (the "Saved"
      // toast already fired) until the user dismisses it; it never re-flushes.
      final row = await db.select(db.pendingEdits).getSingle();
      expect(row.status, 'rejected');
      expect(row.rejectionReason, contains('no longer exists'));
      await outbox.flush();
      expect(_patchCalls, hasLength(1)); // rejected rows are not re-sent

      await outbox.dismissRejected('u1');
      expect(await db.select(db.pendingEdits).get(), isEmpty);
    },
  );

  // A 401 fails no edit: the rows stay pending (not rejected) and go out at
  // the next same-user login. The 401 hook closes the gate synchronously
  // (here: the handler does what the session's hook does), so the flush STOPS
  // at the first 401: the second row is not sent (with one row the test could
  // not tell "stopped" from "skipped"). The flush itself returns normally.
  test('flush 401 keeps every row pending, not rejected, and sends no '
      'further row', () async {
    final db = await _boundDb();
    await seedTrackRow(db, 'u1', revision: 5);
    await seedTrackRow(db, 'u2', revision: 5);
    late final ProviderContainer container;
    container = _container(
      db,
      onPatch: (_) async {
        container.read(serverBindingGateProvider).closeSignedOut();
        return http.Response(
          '{"detail":{"code":"invalid_token","message":"Sign in again."}}',
          401,
          headers: {'content-type': 'application/json'},
        );
      },
    );
    final outbox = container.read(editOutboxProvider);

    for (final uuid in ['u1', 'u2']) {
      await outbox.enqueue(
        uuidId: uuid,
        edit: const MetadataEdit.empty().set('title', 'A'),
        writeMode: EditWriteMode.dbOnly,
        baseRevision: 5,
      );
    }
    await outbox.flush();

    expect(_patchCalls, hasLength(1));
    final rows = await db.select(db.pendingEdits).get();
    expect(rows.map((r) => r.uuidId), unorderedEquals(['u1', 'u2']));
    for (final row in rows) {
      expect(row.status, 'pending');
      expect(row.rejectionReason, isNull);
    }
  });

  test('keep-mine rebases onto the server revision and re-flushes', () async {
    final db = await _boundDb();
    await seedTrackRow(db, 'u1', revision: 5);
    // First flush conflicts (server at 9); then the retry succeeds.
    var conflict = true;
    final outbox = _container(
      db,
      onPatch: (_) async => conflict ? _conflict(9) : _ok(),
    ).read(editOutboxProvider);

    await outbox.enqueue(
      uuidId: 'u1',
      edit: const MetadataEdit.empty().set('title', 'A'),
      writeMode: EditWriteMode.dbOnly,
      baseRevision: 5,
    );
    await outbox.flush(); // -> conflicted
    conflict = false;
    await outbox.resolveKeepMine('u1');

    expect(_patchCalls.last.body['base_revision'], 9); // rebased
    expect(await db.select(db.pendingEdits).get(), isEmpty); // applied
  });

  test(
    'resolveKeepMine is idempotent — a stale second call is a no-op',
    () async {
      final db = await _boundDb();
      await seedTrackRow(db, 'u1', revision: 9);
      // Seed an already-conflicted row directly (rather than via enqueue+flush)
      // so the container can run fully offline — resolveKeepMine's own internal
      // flush() then no-ops, leaving the row exactly as resolveKeepMine's
      // rebase left it, for inspection.
      await db.customStatement(
        "INSERT INTO pending_edits (uuid_id, values_json, write_mode, "
        "base_revision, status, server_revision, "
        "original_values_json, updated_at) "
        "VALUES ('u1', '{\"title\":\"A\"}', 'db_only', 5, 'conflicted', 9, "
        "'{\"title\":\"Old\"}', 0)",
      );
      final outbox = _container(
        db,
        offline: true,
        onPatch: (_) async => _ok(),
      ).read(editOutboxProvider);

      await outbox.resolveKeepMine(
        'u1',
      ); // rebase: baseRevision=9, status=pending
      await outbox.resolveKeepMine('u1'); // stale duplicate call

      final row = await db.select(db.pendingEdits).getSingle();
      expect(row.baseRevision, 9);
      expect(row.status, 'pending');
    },
  );

  test(
    're-editing a conflicted row rebases base onto the server revision',
    () async {
      final db = await _boundDb();
      await seedTrackRow(db, 'u1', revision: 5);
      final outbox = _container(
        db,
        onPatch: (_) async => _conflict(9),
      ).read(editOutboxProvider);

      await outbox.enqueue(
        uuidId: 'u1',
        edit: const MetadataEdit.empty().set('title', 'A'),
        writeMode: EditWriteMode.dbOnly,
        baseRevision: 5,
      );
      await outbox.flush(); // -> conflicted, serverRevision 9

      // A fresh edit on the conflicted row clears the conflict and rebases onto
      // the server revision (not the stale 5) so the next flush won't
      // re-conflict.
      await outbox.enqueue(
        uuidId: 'u1',
        edit: const MetadataEdit.empty().set('title', 'B'),
        writeMode: EditWriteMode.dbOnly,
        baseRevision: 5,
      );

      final row = await db.select(db.pendingEdits).getSingle();
      expect(row.status, 'pending');
      expect(row.baseRevision, 9);
    },
  );

  test('a failing row does not block the rest of the outbox flush', () async {
    final db = await _boundDb();
    await seedTrackRow(db, 'u1', revision: 5);
    await _seedTrack(
      db,
      uuid: 'u2',
      title: 'T2',
      artist: 'A2',
      album: 'Alb2',
      revision: 5,
    );

    // u1's PATCH always 500s (reaches the rethrow); u2 succeeds.
    final outbox = _container(
      db,
      onPatch: (body) async =>
          body['title'] == 'fail' ? http.Response('', 500) : _ok(),
    ).read(editOutboxProvider);

    await outbox.enqueue(
      uuidId: 'u1',
      edit: const MetadataEdit.empty().set('title', 'fail'),
      writeMode: EditWriteMode.dbOnly,
      baseRevision: 5,
    );
    await outbox.enqueue(
      uuidId: 'u2',
      edit: const MetadataEdit.empty().set('title', 'ok'),
      writeMode: EditWriteMode.dbOnly,
      baseRevision: 5,
    );
    await outbox.flush();

    // u1 stays pending (stuck), but u2 flushed despite u1 failing first.
    final remaining = await db.select(db.pendingEdits).get();
    expect(remaining.map((r) => r.uuidId), ['u1']);
  });

  test(
    'master-write toggle with no field edits queues an empty-field re-tag',
    () async {
      final db = await _boundDb();
      await seedTrackRow(db, 'u1', revision: 5);
      final outbox = _container(
        db,
        onPatch: (_) async => _ok(),
      ).read(editOutboxProvider);

      await outbox.enqueue(
        uuidId: 'u1',
        edit:
            const MetadataEdit.empty(), // no field changes — just escalate mode
        writeMode: EditWriteMode.dbAndMaster,
        baseRevision: 5,
      );
      await outbox.flush();

      final body = _patchCalls.single.body;
      expect(body['write_mode'], 'db_and_master');
      expect(body['base_revision'], 5);
      // Only the control fields are sent — no field columns.
      expect(body.keys.toSet(), {'base_revision', 'write_mode'});
    },
  );

  test(
    'take-server lands on current server truth via single-track refetch',
    () async {
      final db = await _boundDb();
      await seedTrackRow(db, 'u1', title: 'Old', revision: 5);
      // The server moved on to "Server" (revision 9) — exactly the value the
      // refetch must converge to, NOT the pre-edit snapshot. This is robust
      // even if a prior `/changes` pull had already advanced the watermark past
      // 9, because the refetch ignores the watermark.
      // The refetch asks the owned-file cleanup for a pass: recorded, not run.
      final cleanup = _RecordingCleanupRunner();
      final outbox = _container(
        db,
        onPatch: (_) async => _conflict(9),
        onGetTrack: (_) async =>
            _trackResponse(title: 'Server', artist: 'ServerA', revision: 9),
        overrides: [ownedFileCleanupRunnerProvider.overrideWithValue(cleanup)],
      ).read(editOutboxProvider);

      await outbox.enqueue(
        uuidId: 'u1',
        edit: const MetadataEdit.empty().set('title', 'New'),
        writeMode: EditWriteMode.dbOnly,
        baseRevision: 5,
      );
      await outbox.flush(); // -> conflicted
      expect(
        (await db.select(db.pendingEdits).getSingle()).status,
        'conflicted',
      );
      expect(_getCalls, ['u1'], reason: 'the 409 compares against the server');
      // The optimistic edit is searchable until the resolution.
      expect(
        await db
            .customSelect(
              "SELECT rowid FROM fts_tracks WHERE fts_tracks MATCH 'New'",
            )
            .get(),
        hasLength(1),
      );

      await outbox.resolveTakeServer('u1');
      expect(_getCalls, ['u1', 'u1'], reason: 'the take-server refetch');

      // Converged to the server's current value (not 'Old', not 'New'); the
      // pending row is gone and the local revision matches the server.
      final meta = await db
          .customSelect("SELECT title FROM trackmetadata WHERE uuid_id='u1'")
          .getSingle();
      expect(meta.read<String>('title'), 'Server');
      expect(await db.select(db.pendingEdits).get(), isEmpty);
      final rev =
          (await db
                  .customSelect(
                    "SELECT revision AS r FROM tracks WHERE uuid_id='u1'",
                  )
                  .getSingle())
              .read<int>('r');
      expect(rev, 9);
      // FTS reflects server truth: the edited term gone, the server term
      // present.
      final newHits = await db
          .customSelect(
            "SELECT rowid FROM fts_tracks WHERE fts_tracks MATCH 'New'",
          )
          .get();
      expect(newHits, isEmpty);
      final serverHits = await db
          .customSelect(
            "SELECT rowid FROM fts_tracks WHERE fts_tracks MATCH 'Server'",
          )
          .get();
      expect(serverHits, hasLength(1));
    },
  );

  test(
    'flush 200 records the returned revision so the next edit rebases',
    () async {
      final db = await _boundDb();
      await seedTrackRow(db, 'u1', revision: 5);
      // Tiny server model: an edit succeeds only when base_revision matches,
      // and bumps the revision it returns. A stale base would 409 here.
      var serverRev = 5;
      final outbox = _container(
        db,
        onPatch: (body) async {
          if (body['base_revision'] != serverRev) return _conflict(serverRev);
          serverRev += 1;
          return http.Response(
            jsonEncode({
              'uuid_id': 'u1',
              'revision': serverRev,
              'master_written': false,
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        },
      ).read(editOutboxProvider);

      await outbox.enqueue(
        uuidId: 'u1',
        edit: const MetadataEdit.empty().set('title', 'A'),
        writeMode: EditWriteMode.dbOnly,
        baseRevision: 5,
      );
      await outbox.flush();

      // The 200 recorded the new revision locally.
      final revAfterFirst =
          (await db
                  .customSelect(
                    "SELECT revision AS r FROM tracks WHERE uuid_id='u1'",
                  )
                  .getSingle())
              .read<int>('r');
      expect(revAfterFirst, 6);

      // A second edit reads the fresh local revision as its base, so it flushes
      // without 409-ing against this client's own prior edit.
      await outbox.enqueue(
        uuidId: 'u1',
        edit: const MetadataEdit.empty().set('title', 'B'),
        writeMode: EditWriteMode.dbOnly,
        baseRevision: revAfterFirst,
      );
      await outbox.flush();

      expect(await db.select(db.pendingEdits).get(), isEmpty);
      final revAfterSecond =
          (await db
                  .customSelect(
                    "SELECT revision AS r FROM tracks WHERE uuid_id='u1'",
                  )
                  .getSingle())
              .read<int>('r');
      expect(revAfterSecond, 7);
    },
  );

  group('own edits vs downloaded-file staleness', () {
    Future<void> markDownloaded(AppDatabase db, int downloadedAtRevision) =>
        db.customStatement(
          "UPDATE tracks SET file_path = '/local/u1.flac', "
          "downloaded_at_revision = ? WHERE uuid_id = 'u1'",
          [downloadedAtRevision],
        );

    Future<TrackUI> track(AppDatabase db) async =>
        TrackUI.fromQueryRow((await db.getTrackByUuid('u1')).single);

    test(
      'a successful flush on a current download does not make it stale',
      () async {
        final db = await _boundDb();
        await seedTrackRow(db, 'u1', revision: 5);
        await markDownloaded(db, 5);
        final outbox = _container(
          db,
          onPatch: (_) async => _ok(),
        ).read(editOutboxProvider);

        await outbox.enqueue(
          uuidId: 'u1',
          edit: const MetadataEdit.empty().set('title', 'Mine'),
          writeMode: EditWriteMode.dbOnly,
          baseRevision: 5,
        );
        await outbox.flush();

        final t = await track(db);
        expect(t.revision, 6);
        expect(t.downloadedAtRevision, 6);
        expect(t.isStaleDownload, isFalse);
      },
    );

    test(
      'a successful flush on an already-stale download keeps it stale',
      () async {
        final db = await _boundDb();
        await seedTrackRow(db, 'u1', revision: 5);
        // Downloaded at 4; a server-side change (e.g. conversion) took it to 5.
        await markDownloaded(db, 4);
        final outbox = _container(
          db,
          onPatch: (_) async => _ok(),
        ).read(editOutboxProvider);

        await outbox.enqueue(
          uuidId: 'u1',
          edit: const MetadataEdit.empty().set('title', 'Mine'),
          writeMode: EditWriteMode.dbOnly,
          baseRevision: 5,
        );
        await outbox.flush();

        final t = await track(db);
        expect(t.revision, 6);
        expect(t.downloadedAtRevision, 4);
        expect(t.isStaleDownload, isTrue);
      },
    );

    test('a self-resolved 409 carries a current download forward only when the '
        'server audio/artwork is unchanged', () async {
      for (final serverCodec in [null, 'aac']) {
        final db = await _boundDb();
        await seedTrackRow(db, 'u1', revision: 5);
        await markDownloaded(db, 5);
        final outbox = _container(
          db,
          onPatch: (_) async => _conflict(8),
          onGetTrack: (_) async {
            final resp = _trackResponse(
              title: 'Mine',
              artist: 'OldA',
              album: 'OldAlb',
              revision: 8,
            );
            final json = jsonDecode(resp.body) as Map<String, dynamic>;
            (json['metadata'] as Map<String, dynamic>)['codec'] = serverCodec;
            return http.Response(
              jsonEncode(json),
              200,
              headers: {'content-type': 'application/json'},
            );
          },
        ).read(editOutboxProvider);

        await outbox.enqueue(
          uuidId: 'u1',
          edit: const MetadataEdit.empty().set('title', 'Mine'),
          writeMode: EditWriteMode.dbOnly,
          baseRevision: 5,
        );
        await outbox.flush();

        final t = await track(db);
        expect(t.revision, 8);
        if (serverCodec == null) {
          expect(
            t.isStaleDownload,
            isFalse,
            reason: 'only our own tag edit changed server-side',
          );
        } else {
          expect(
            t.isStaleDownload,
            isTrue,
            reason: 'the server audio changed too (e.g. a conversion)',
          );
        }
      }
    });

    test(
      'a self-resolved 409 keeps the download stale when a pull already '
      'applied a server change (e.g. a conversion) to the local row',
      () async {
        final db = await _boundDb();
        await seedTrackRow(db, 'u1', revision: 5);
        await markDownloaded(db, 5);
        final outbox = _container(
          db,
          onPatch: (_) async => _conflict(8),
          onGetTrack: (_) async {
            final resp = _trackResponse(
              title: 'Mine',
              artist: 'OldA',
              album: 'OldAlb',
              revision: 8,
            );
            final json = jsonDecode(resp.body) as Map<String, dynamic>;
            (json['metadata'] as Map<String, dynamic>)['codec'] = 'aac';
            return http.Response(
              jsonEncode(json),
              200,
              headers: {'content-type': 'application/json'},
            );
          },
        ).read(editOutboxProvider);

        await outbox.enqueue(
          uuidId: 'u1',
          edit: const MetadataEdit.empty().set('title', 'Mine'),
          writeMode: EditWriteMode.dbOnly,
          baseRevision: 5,
        );
        // While the edit sat pending, a /changes pull applied the server's
        // conversion (rev 7): the local audio fields now equal server truth,
        // so they no longer describe what the downloaded file holds.
        await db.customStatement(
          "UPDATE trackmetadata SET codec = 'aac' WHERE uuid_id = 'u1'",
        );
        await db.customStatement(
          "UPDATE tracks SET revision = 7 WHERE uuid_id = 'u1'",
        );
        await outbox.flush();

        final t = await track(db);
        expect(
          await db.select(db.pendingEdits).get(),
          isEmpty,
          reason: 'the 409 was still resolved as our own applied edit',
        );
        expect(t.revision, 8);
        expect(t.downloadedAtRevision, 5);
        expect(t.isStaleDownload, isTrue);
      },
    );
  });

  test(
    'flush 422 reverts the optimistic write and surfaces a rejection',
    () async {
      final db = await _boundDb();
      await seedTrackRow(db, 'u1', title: 'Old', revision: 5);
      // FastAPI-style string detail (e.g. the empty-track guard) — it becomes
      // the user-visible reason.
      final outbox = _container(
        db,
        onPatch: (_) async => http.Response(
          jsonEncode({'detail': 'Edit would leave the track with no title'}),
          422,
          headers: {'content-type': 'application/json'},
        ),
      ).read(editOutboxProvider);

      await outbox.enqueue(
        uuidId: 'u1',
        edit: const MetadataEdit.empty().set('title', 'Rejected'),
        writeMode: EditWriteMode.dbOnly,
        baseRevision: 5,
      );
      // Optimistic write applied the (to-be-rejected) value.
      expect(
        (await db
                .customSelect(
                  "SELECT title FROM trackmetadata WHERE uuid_id='u1'",
                )
                .getSingle())
            .read<String>('title'),
        'Rejected',
      );

      await outbox.flush(); // -> 422, permanent rejection

      // The rejected value did not linger: reverted to the snapshot — and the
      // rejection is user-visible (row kept with the server's reason) instead
      // of a silent developer.log.
      final meta = await db
          .customSelect("SELECT title FROM trackmetadata WHERE uuid_id='u1'")
          .getSingle();
      expect(meta.read<String>('title'), 'Old');
      final row = await db.select(db.pendingEdits).getSingle();
      expect(row.status, 'rejected');
      expect(row.rejectionReason, contains('no title'));

      await outbox.dismissRejected('u1');
      expect(await db.select(db.pendingEdits).get(), isEmpty);
    },
  );

  // The person saves a new edit on a track whose earlier edit was rejected, and
  // a Dismiss of that rejection (tapped in a sheet opened before the save)
  // lands after the save.
  test(
    'a Dismiss landing after a new save keeps the edit, which is sent',
    () async {
      final db = await _boundDb();
      await seedTrackRow(db, 'u1', title: 'Old', revision: 5);
      var patches = 0;
      final outbox = _container(
        db,
        onPatch: (_) async => ++patches == 1
            ? http.Response(
                jsonEncode({'detail': 'locked field'}),
                422,
                headers: {'content-type': 'application/json'},
              )
            : _ok(),
      ).read(editOutboxProvider);

      await outbox.enqueue(
        uuidId: 'u1',
        edit: const MetadataEdit.empty().set('title', 'Refused'),
        writeMode: EditWriteMode.dbOnly,
        baseRevision: 5,
      );
      await outbox.flush(); // -> 422: rejected, shown with Dismiss
      expect((await db.select(db.pendingEdits).getSingle()).status, 'rejected');

      // Both run together: the save, then the Dismiss.
      final save = outbox.enqueue(
        uuidId: 'u1',
        edit: const MetadataEdit.empty().set('title', 'Second'),
        writeMode: EditWriteMode.dbOnly,
        baseRevision: 5,
      );
      final dismiss = outbox.dismissRejected('u1');
      await Future.wait([save, dismiss]);
      // A Dismiss arriving once the save is in changes nothing either.
      await outbox.dismissRejected('u1');

      final rows = await db.select(db.pendingEdits).get();
      expect(rows, hasLength(1), reason: 'the Dismiss deleted the new edit');
      expect(rows.single.status, 'pending');
      expect(jsonDecode(rows.single.valuesJson), {'title': 'Second'});

      await outbox.flush();
      expect(
        _patchCalls.last.body['title'],
        'Second',
        reason: 'the new edit reaches the server',
      );
      expect(await db.select(db.pendingEdits).get(), isEmpty);
    },
  );

  // A pull that lands between an edit and its rejection makes the rejected
  // row's "before" snapshot stale: a new edit joining that row must not
  // revert to it.
  test(
    'a rejected re-edit reverts to the values from before it, not older',
    () async {
      final db = await _boundDb();
      await seedTrackRow(db, 'u1', title: 'Old', revision: 5);
      final outbox = _container(
        db,
        onPatch: (_) async => http.Response(
          jsonEncode({'detail': 'locked field'}),
          422,
          headers: {'content-type': 'application/json'},
        ),
      ).read(editOutboxProvider);

      await outbox.enqueue(
        uuidId: 'u1',
        edit: const MetadataEdit.empty().set('title', 'Mine'),
        writeMode: EditWriteMode.dbOnly,
        baseRevision: 5,
      );
      // A `/changes` pull lands while the edit waits: server truth moves on.
      await db.customStatement(
        "UPDATE trackmetadata SET title = 'ServerNew' WHERE uuid_id = 'u1'",
      );
      await db.customStatement(
        "UPDATE tracks SET revision = 9 WHERE uuid_id = 'u1'",
      );
      await outbox.flush(); // -> 422: rejected; 'ServerNew' stays

      Future<String> title() async =>
          (await db
                  .customSelect(
                    "SELECT title FROM trackmetadata WHERE uuid_id = 'u1'",
                  )
                  .getSingle())
              .read<String>('title');
      expect(await title(), 'ServerNew');

      // A new edit of the same field, refused again.
      await outbox.enqueue(
        uuidId: 'u1',
        edit: const MetadataEdit.empty().set('title', 'Second'),
        writeMode: EditWriteMode.dbOnly,
        baseRevision: 9,
      );
      await outbox.flush(); // -> 422

      expect(
        await title(),
        'ServerNew',
        reason: 'the revert used the stale snapshot from before the pull',
      );
    },
  );

  test(
    'flush 422 with a validation-list detail shows the generic reason',
    () async {
      final db = await _boundDb();
      await seedTrackRow(db, 'u1', title: 'Old', revision: 5);
      // Pydantic's list detail is developer text, not a user-facing reason.
      final outbox = _container(
        db,
        onPatch: (_) async => http.Response(
          jsonEncode({
            'detail': [
              {
                'loc': ['body', 'year'],
                'msg': 'Input should be a valid integer',
              },
            ],
          }),
          422,
          headers: {'content-type': 'application/json'},
        ),
      ).read(editOutboxProvider);

      await outbox.enqueue(
        uuidId: 'u1',
        edit: const MetadataEdit.empty().set('title', 'Rejected'),
        writeMode: EditWriteMode.dbOnly,
        baseRevision: 5,
      );
      await outbox.flush();

      final row = await db.select(db.pendingEdits).getSingle();
      expect(row.status, 'rejected');
      expect(
        row.rejectionReason,
        'Rejected by the server (invalid or locked field)',
      );
    },
  );

  test(
    'flush 409 name_in_use is a refused edit, not a revision conflict',
    () async {
      final db = await _boundDb();
      await seedTrackRow(db, 'u1', title: 'Old', revision: 5);
      const sentence =
          'Another track in your library already has this file name.';
      var trackReads = 0;
      final outbox = _container(
        db,
        onPatch: (_) async => http.Response(
          jsonEncode({
            'detail': {
              'error': 'name_in_use',
              'message': sentence,
              'retryable': false,
            },
          }),
          409,
          headers: {'content-type': 'application/json'},
        ),
        onGetTrack: (uuid) async {
          trackReads++;
          return _trackResponse(uuid: uuid, title: 'Rejected');
        },
      ).read(editOutboxProvider);

      await outbox.enqueue(
        uuidId: 'u1',
        edit: const MetadataEdit.empty().set('artist', 'Rejected'),
        writeMode: EditWriteMode.dbAndMaster,
        baseRevision: 5,
      );
      await outbox.flush(); // -> 409 name_in_use
      final sent = _patchCalls.length;

      final meta = await db
          .customSelect("SELECT artist FROM trackmetadata WHERE uuid_id='u1'")
          .getSingle();
      expect(
        meta.read<String>('artist'),
        isNot('Rejected'),
        reason: 'the optimistic write is reverted',
      );
      final row = await db.select(db.pendingEdits).getSingle();
      expect(row.status, 'rejected');
      expect(row.rejectionReason, sentence);
      expect(row.serverRevision, isNull);
      expect(trackReads, 0, reason: 'not a conflict: nothing to compare');

      await outbox.flush();
      expect(_patchCalls.length, sent, reason: 'a rejected edit is not resent');
    },
  );

  test(
    'a name_in_use 409 without a message never shows the error code',
    () async {
      final db = await _boundDb();
      await seedTrackRow(db, 'u1', title: 'Old', revision: 5);
      final outbox = _container(
        db,
        onPatch: (_) async => http.Response(
          jsonEncode({
            'detail': {'error': 'name_in_use', 'retryable': false},
          }),
          409,
          headers: {'content-type': 'application/json'},
        ),
      ).read(editOutboxProvider);

      await outbox.enqueue(
        uuidId: 'u1',
        edit: const MetadataEdit.empty().set('artist', 'Rejected'),
        writeMode: EditWriteMode.dbAndMaster,
        baseRevision: 5,
      );
      await outbox.flush();

      final row = await db.select(db.pendingEdits).getSingle();
      expect(row.status, 'rejected');
      expect(
        row.rejectionReason,
        'Another track in your library already has this file name.',
      );
    },
  );

  test(
    'a 507 edit stays pending and is sent again at the next flush',
    () async {
      final db = await _boundDb();
      await seedTrackRow(db, 'u1', title: 'Old', revision: 5);
      var answer = http.Response(
        jsonEncode({
          'detail': {
            'error': 'insufficient_storage',
            'message': "The server's disk is full. The tags were not changed.",
            'retryable': true,
          },
        }),
        507,
        headers: {'content-type': 'application/json'},
      );
      final outbox = _container(
        db,
        onPatch: (_) async => answer,
      ).read(editOutboxProvider);
      await outbox.enqueue(
        uuidId: 'u1',
        edit: const MetadataEdit.empty().set('title', 'A'),
        writeMode: EditWriteMode.dbAndMaster,
        baseRevision: 5,
      );

      await outbox.flush();

      final sentFirst = _patchCalls.length;
      final row = await db.select(db.pendingEdits).getSingle();
      expect(
        (row.status, row.baseRevision, row.serverRevision),
        ('pending', 5, null),
      );
      expect(jsonDecode(row.valuesJson), {'title': 'A'});
      final title = await db
          .customSelect("SELECT title FROM trackmetadata WHERE uuid_id='u1'")
          .getSingle();
      expect(title.read<String>('title'), 'A', reason: 'the edit is kept');

      answer = _ok(); // the disk has room again
      await outbox.flush();
      expect(_patchCalls.length, sentFirst + 1);
      expect(await db.select(db.pendingEdits).get(), isEmpty);
    },
  );

  // The server refuses a body over its size cap with 413, and answers the
  // same body the same way every time. Kept pending, it would be resent on
  // every flush, and the track's later edits merged into it would never
  // reach the server.
  test('flush 413 (too large) reverts the optimistic write and is a '
      'rejection that is not sent again', () async {
    final db = await _boundDb();
    await seedTrackRow(db, 'u1', title: 'Old', revision: 5);
    final outbox = _container(
      db,
      onPatch: (_) async => http.Response(
        jsonEncode({
          'detail': {
            'error': 'request_too_large',
            'message': 'Request body exceeds the size limit.',
            'retryable': false,
          },
        }),
        413,
        headers: {'content-type': 'application/json'},
      ),
    ).read(editOutboxProvider);

    await outbox.enqueue(
      uuidId: 'u1',
      edit: const MetadataEdit.empty().set('title', 'Very long'),
      writeMode: EditWriteMode.dbOnly,
      baseRevision: 5,
    );
    await outbox.flush(); // -> 413
    final sent = _patchCalls.length;

    final meta = await db
        .customSelect("SELECT title FROM trackmetadata WHERE uuid_id='u1'")
        .getSingle();
    expect(meta.read<String>('title'), 'Old');
    final row = await db.select(db.pendingEdits).getSingle();
    expect(row.status, 'rejected');
    expect(
      row.rejectionReason,
      'The server did not accept this edit. It was too large.',
    );

    await outbox.flush();
    expect(_patchCalls.length, sent, reason: 'a rejected edit is not resent');
  });

  // The server refuses some edits with a 5xx it marks `retryable: false`: a
  // track's file it may not read (500), a library folder it may not enter
  // (503). That is a state of the server its admin can put right, so the
  // person's edit is kept as they made it, waits with the server's sentence,
  // and is sent again at the next flush.
  test('a server error marked not retryable keeps the edit pending with the '
      "server's sentence and sends it again", () async {
    const sentence =
        "The server doesn't have permission to read this music. "
        "The server's admin needs to fix it.";
    for (final (status, code) in [
      (500, 'track_file_unreadable'),
      (503, 'library_folder_unusable'),
    ]) {
      final db = await _boundDb();
      await seedTrackRow(db, 'u1', title: 'Old', revision: 5);
      var refuse = true;
      final outbox = _container(
        db,
        onPatch: (_) async => refuse
            ? http.Response(
                jsonEncode({
                  'detail': {
                    'error': code,
                    'message': sentence,
                    'retryable': false,
                  },
                }),
                status,
                headers: {'content-type': 'application/json'},
              )
            : _ok(),
      ).read(editOutboxProvider);

      await outbox.enqueue(
        uuidId: 'u1',
        edit: const MetadataEdit.empty().set('title', 'A'),
        writeMode: EditWriteMode.dbAndMaster,
        baseRevision: 5,
      );
      await outbox.flush();
      expect(_patchCalls.length, 1, reason: '$status: sent once');

      final meta = await db
          .customSelect("SELECT title FROM trackmetadata WHERE uuid_id='u1'")
          .getSingle();
      expect(
        meta.read<String>('title'),
        'A',
        reason: "$status: the person's edit is kept",
      );
      final row = await db.select(db.pendingEdits).getSingle();
      expect(row.status, 'pending', reason: '$status');
      expect(row.rejectionReason, sentence, reason: '$status');
      expect(row.rejectionReason, isNot(contains(code)), reason: '$status');

      refuse = false;
      await outbox.flush();
      expect(
        _patchCalls.length,
        2,
        reason: '$status: the waiting edit is sent again once',
      );
      expect(
        await db.select(db.pendingEdits).get(),
        isEmpty,
        reason: '$status: accepted, the row and its sentence are gone',
      );
    }
  });

  test('a folder refusal keeps every waiting edit pending and none is '
      'reverted', () async {
    const sentence =
        "The server doesn't have permission to read this music. "
        "The server's admin needs to fix it.";
    final db = await _boundDb();
    for (var i = 0; i < 50; i++) {
      await seedTrackRow(db, 'u$i', title: 'Old', revision: 5);
    }
    final outbox = _container(
      db,
      onPatch: (_) async => http.Response(
        jsonEncode({
          'detail': {
            'error': 'library_folder_unusable',
            'message': sentence,
            'retryable': false,
          },
        }),
        503,
        headers: {'content-type': 'application/json'},
      ),
    ).read(editOutboxProvider);
    for (var i = 0; i < 50; i++) {
      await outbox.enqueue(
        uuidId: 'u$i',
        edit: const MetadataEdit.empty().set('title', 'A$i'),
        writeMode: EditWriteMode.dbOnly,
        baseRevision: 5,
      );
    }
    await outbox.flush();
    expect(_patchCalls.length, 50, reason: 'each edit is sent once');

    final rows = await db.select(db.pendingEdits).get();
    expect(rows, hasLength(50));
    expect(rows.map((r) => (r.status, r.rejectionReason)).toSet(), {
      ('pending', sentence),
    });
    final titles = await db
        .customSelect('SELECT uuid_id, title FROM trackmetadata')
        .get();
    expect(
      {
        for (final t in titles)
          t.read<String>('uuid_id'): t.read<String>('title'),
      },
      {for (var i = 0; i < 50; i++) 'u$i': 'A$i'},
    );
  });

  test(
    "a waiting edit answered otherwise loses the server's sentence",
    () async {
      const sentence =
          "The server doesn't have permission to read this music. "
          "The server's admin needs to fix it.";
      final db = await _boundDb();
      await seedTrackRow(db, 'u1', title: 'Old', revision: 5);
      var refuse = true;
      final outbox = _container(
        db,
        onPatch: (_) async => refuse
            ? http.Response(
                jsonEncode({
                  'detail': {
                    'error': 'library_folder_unusable',
                    'message': sentence,
                    'retryable': false,
                  },
                }),
                503,
                headers: {'content-type': 'application/json'},
              )
            : _conflict(7),
      ).read(editOutboxProvider);
      await outbox.enqueue(
        uuidId: 'u1',
        edit: const MetadataEdit.empty().set('title', 'A'),
        writeMode: EditWriteMode.dbOnly,
        baseRevision: 5,
      );
      await outbox.flush();
      expect(
        (await db.select(db.pendingEdits).getSingle()).rejectionReason,
        sentence,
      );

      refuse = false;
      await outbox.flush();
      final row = await db.select(db.pendingEdits).getSingle();
      expect(
        (row.status, row.serverRevision, row.rejectionReason),
        ('conflicted', 7, null),
      );
    },
  );

  // A master-file edit the server refused waits; another device then makes
  // the same value change in the database only, at a newer revision. The
  // equal title does not show that the file was written, so the waiting
  // master write is kept for the person to resolve, not dropped.
  test('a refused master-file edit is not taken as applied by an equal '
      'database value', () async {
    const sentence =
        "The server doesn't have permission to read this music. "
        "The server's admin needs to fix it.";
    final db = await _boundDb();
    await seedTrackRow(db, 'u1', title: 'Old', revision: 5);
    var refuse = true;
    final outbox = _container(
      db,
      onPatch: (_) async => refuse
          ? http.Response(
              jsonEncode({
                'detail': {
                  'error': 'track_file_unreadable',
                  'message': sentence,
                  'retryable': false,
                },
              }),
              500,
              headers: {'content-type': 'application/json'},
            )
          : _conflict(7),
      onGetTrack: (_) async => _trackResponse(
        title: 'A',
        artist: 'OldA',
        album: 'OldAlb',
        revision: 7,
      ),
    ).read(editOutboxProvider);
    await outbox.enqueue(
      uuidId: 'u1',
      edit: const MetadataEdit.empty().set('title', 'A'),
      writeMode: EditWriteMode.dbAndMaster,
      baseRevision: 5,
    );
    await outbox.flush();
    expect(
      (await db.select(db.pendingEdits).getSingle()).rejectionReason,
      sentence,
    );

    refuse = false;
    await outbox.flush();
    final rows = await db.select(db.pendingEdits).get();
    expect(rows, hasLength(1), reason: 'the master write is kept');
    final row = rows.single;
    expect(
      (row.status, row.serverRevision, row.writeMode),
      ('conflicted', 7, 'db_and_master'),
    );
  });

  // An answer between the refusal and the equal-value conflict that settles
  // nothing (a retryable 409 while the track is being deleted) leaves the
  // edit pending and must not make it lose the sentence it waited with:
  // that sentence is what keeps the master write from being taken as applied.
  group('a waiting master-file edit across an answer that settles nothing', () {
    const sentence =
        "The server doesn't have permission to read this music. "
        "The server's admin needs to fix it.";
    http.Response refusal() => http.Response(
      jsonEncode({
        'detail': {
          'error': 'track_file_unreadable',
          'message': sentence,
          'retryable': false,
        },
      }),
      500,
      headers: {'content-type': 'application/json'},
    );
    http.Response pendingDeletion() => http.Response(
      jsonEncode({
        'detail': {
          'error': 'track_pending_deletion',
          'message': 'This track is being deleted.',
          'retryable': true,
        },
      }),
      409,
      headers: {'content-type': 'application/json'},
    );

    Future<(AppDatabase, EditOutbox, void Function(http.Response))>
    start() async {
      final db = await _boundDb();
      await seedTrackRow(db, 'u1', title: 'Old', revision: 5);
      var answer = refusal();
      final outbox = _container(
        db,
        onPatch: (_) async => answer,
        onGetTrack: (_) async => _trackResponse(
          title: 'A',
          artist: 'OldA',
          album: 'OldAlb',
          revision: 7,
        ),
      ).read(editOutboxProvider);
      await outbox.enqueue(
        uuidId: 'u1',
        edit: const MetadataEdit.empty().set('title', 'A'),
        writeMode: EditWriteMode.dbAndMaster,
        baseRevision: 5,
      );
      await outbox.flush();
      expect(
        (await db.select(db.pendingEdits).getSingle()).rejectionReason,
        sentence,
      );
      return (db, outbox, (http.Response r) => answer = r);
    }

    test('a retryable 409 keeps the sentence, so an equal database value is '
        'still not taken as applied', () async {
      final (db, outbox, answerWith) = await start();

      answerWith(pendingDeletion());
      await outbox.flush();
      final waiting = await db.select(db.pendingEdits).getSingle();
      expect((waiting.status, waiting.rejectionReason), ('pending', sentence));

      answerWith(_conflict(7));
      await outbox.flush();
      final rows = await db.select(db.pendingEdits).get();
      expect(rows, hasLength(1), reason: 'the master write is kept');
      expect(
        (rows.single.status, rows.single.serverRevision),
        ('conflicted', 7),
      );
    });

    test('a later 200 removes the row and its sentence', () async {
      final (db, outbox, answerWith) = await start();

      answerWith(pendingDeletion());
      await outbox.flush();
      expect(
        (await db.select(db.pendingEdits).getSingle()).rejectionReason,
        sentence,
      );

      answerWith(_ok());
      await outbox.flush();
      expect(await db.select(db.pendingEdits).get(), isEmpty);
    });
  });

  // A 5xx that does not say it is final (a string detail, as the master
  // swap's 503 answers, or a body without `retryable: false`) keeps the
  // edit pending and sends it again at the next flush.
  test('a server error not marked final keeps the edit pending and sends it '
      'again', () async {
    for (final (status, detail) in <(int, Object)>[
      (503, 'The track is being replaced. Try again shortly.'),
      (500, 'Master file write failed'),
      (
        503,
        {
          'error': 'library_folder_unusable',
          'message': 'Busy.',
          'retryable': true,
        },
      ),
    ]) {
      final db = await _boundDb();
      await seedTrackRow(db, 'u1', title: 'Old', revision: 5);
      final outbox = _container(
        db,
        onPatch: (_) async => http.Response(
          jsonEncode({'detail': detail}),
          status,
          headers: {'content-type': 'application/json'},
        ),
      ).read(editOutboxProvider);

      await outbox.enqueue(
        uuidId: 'u1',
        edit: const MetadataEdit.empty().set('title', 'A'),
        writeMode: EditWriteMode.dbAndMaster,
        baseRevision: 5,
      );
      await outbox.flush();
      final sent = _patchCalls.length;

      final row = await db.select(db.pendingEdits).getSingle();
      expect(
        (row.status, row.rejectionReason),
        ('pending', null),
        reason: '$status $detail',
      );
      final meta = await db
          .customSelect("SELECT title FROM trackmetadata WHERE uuid_id='u1'")
          .getSingle();
      expect(
        meta.read<String>('title'),
        'A',
        reason: '$status $detail: the edit is kept',
      );

      await outbox.flush();
      expect(
        _patchCalls.length,
        greaterThan(sent),
        reason: '$status $detail: the edit is sent again',
      );
    }
  });

  test(
    'flush 422 must not revert over newer server truth pulled while pending',
    () async {
      final db = await _boundDb();
      await seedTrackRow(db, 'u1', title: 'Old', revision: 5);
      final outbox = _container(
        db,
        onPatch: (_) async => http.Response('', 422),
      ).read(editOutboxProvider);

      await outbox.enqueue(
        uuidId: 'u1',
        edit: const MetadataEdit.empty().set('title', 'Mine'),
        writeMode: EditWriteMode.dbOnly,
        baseRevision: 5,
      );
      // While the row waits (e.g. its first flush hit a transient network
      // error), a `/changes` pull lands: the blind full-row upsert overwrites
      // the optimistic value with newer server truth and advances the
      // watermark past it.
      await db.customStatement(
        "UPDATE trackmetadata SET title = 'ServerNew' WHERE uuid_id = 'u1'",
      );
      await db.customStatement(
        "UPDATE tracks SET revision = 9 WHERE uuid_id = 'u1'",
      );

      await outbox.flush(); // -> 422, permanent rejection

      // The revert must not resurrect the pre-edit snapshot over server truth
      // that is at/below the watermark — no pull will ever re-send it.
      final title =
          (await db
                  .customSelect(
                    "SELECT title FROM trackmetadata WHERE uuid_id = 'u1'",
                  )
                  .getSingle())
              .read<String>('title');
      expect(
        title,
        'ServerNew',
        reason:
            'the 422 revert clobbered already-synced server truth with '
            'the stale pre-edit snapshot',
      );
    },
  );

  test(
    'a committed PATCH whose response was lost must not conflict with itself',
    () async {
      final db = await _boundDb();
      await seedTrackRow(db, 'u1', revision: 5);
      // Tiny server model: attempt 1 COMMITS (revision 5 -> 6) but the
      // response is lost at transport level — the documented Future.timeout
      // caveat: the server may finish although the client saw an error.
      // ApiClient's retry (patchTrack passes retry: true) then re-sends the
      // identical body with the now-stale base_revision 5 and gets a 409
      // against the client's own already-applied edit.
      var serverRev = 5;
      var serverTitle = 'Old';
      var attempts = 0;
      final outbox = _container(
        db,
        onPatch: (body) async {
          attempts += 1;
          if (attempts == 1) {
            serverRev += 1; // committed server-side...
            serverTitle = body['title'] as String;
            throw http.ClientException('connection reset'); // ...response lost
          }
          if (body['base_revision'] != serverRev) return _conflict(serverRev);
          serverRev += 1;
          serverTitle = body['title'] as String;
          return http.Response(
            jsonEncode({
              'uuid_id': 'u1',
              'revision': serverRev,
              'master_written': false,
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        },
        onGetTrack: (_) async => _trackResponse(
          title: serverTitle,
          artist: 'OldA',
          album: 'OldAlb',
          revision: serverRev,
        ),
      ).read(editOutboxProvider);

      await outbox.enqueue(
        uuidId: 'u1',
        edit: const MetadataEdit.empty().set('title', 'A'),
        writeMode: EditWriteMode.dbOnly,
        baseRevision: 5,
      );
      await outbox.flush();

      // The edit IS applied server-side; the user must not be asked to resolve
      // a conflict against their own values. The row resolves away and the
      // local revision catches up to the server's.
      final conflicted = await (db.select(
        db.pendingEdits,
      )..where((t) => t.status.equals('conflicted'))).get();
      expect(
        conflicted,
        isEmpty,
        reason:
            'the transport-retried PATCH manufactured a 409 conflict '
            'prompt against the client\'s own committed edit',
      );
      expect(await db.select(db.pendingEdits).get(), isEmpty);
      final rev =
          (await db
                  .customSelect(
                    "SELECT revision AS r FROM tracks WHERE uuid_id='u1'",
                  )
                  .getSingle())
              .read<int>('r');
      expect(rev, 6);
    },
  );

  test(
    'empty-edit master-retag batch that 409s must not be silently dropped',
    () async {
      final db = await _boundDb();
      await seedTrackRow(db, 'u1', revision: 5);
      final outbox = _container(
        db,
        onPatch: (_) async => _conflict(9),
        onGetTrack: (_) async => _trackResponse(revision: 9),
      ).read(editOutboxProvider);

      // The "flip 'Update master file on server', Save with no field edits"
      // re-tag flow: an empty edit is still queued when write mode escalates
      // to db_and_master (see `enqueue`'s isEmpty/dbOnly guard).
      await outbox.enqueue(
        uuidId: 'u1',
        edit: const MetadataEdit.empty(),
        writeMode: EditWriteMode.dbAndMaster,
        baseRevision: 5,
      );
      await outbox.flush();

      // An empty batch has no field to verify server-side, so a 409 on it must
      // never be treated as "already applied" — that would silently drop the
      // master retag with no visible surface. It must land in the normal
      // conflict path instead.
      final row = await db.select(db.pendingEdits).getSingle();
      expect(row.status, 'conflicted');
      expect(row.serverRevision, 9);
    },
  );

  test(
    'NFD edit applied server-side as NFC must not conflict with itself',
    () async {
      final db = await _boundDb();
      await seedTrackRow(db, 'u1', revision: 5);
      const decomposed = 'Café'; // e + combining acute accent (NFD)
      const composed = 'Café'; // single precomposed é (NFC)
      var serverRev = 5;
      var serverArtist = 'OldA';
      var attempts = 0;
      final outbox = _container(
        db,
        onPatch: (body) async {
          attempts += 1;
          if (attempts == 1) {
            serverRev += 1; // committed server-side, NFC-normalized...
            serverArtist = composed;
            throw http.ClientException('connection reset'); // ...response lost
          }
          if (body['base_revision'] != serverRev) return _conflict(serverRev);
          serverRev += 1;
          serverArtist = body['artist'] as String;
          return _ok();
        },
        onGetTrack: (_) async =>
            _trackResponse(artist: serverArtist, revision: serverRev),
      ).read(editOutboxProvider);

      await outbox.enqueue(
        uuidId: 'u1',
        edit: const MetadataEdit.empty().set('artist', decomposed),
        writeMode: EditWriteMode.dbOnly,
        baseRevision: 5,
      );
      await outbox.flush();

      // The server NFC-normalizes the artist on write; comparing raw code
      // units without normalizing manufactures a false conflict against the
      // client's own already-applied edit.
      final conflicted = await (db.select(
        db.pendingEdits,
      )..where((t) => t.status.equals('conflicted'))).get();
      expect(
        conflicted,
        isEmpty,
        reason:
            'byte comparison of NFD vs the server\'s NFC-normalized '
            'value manufactured a false conflict against the client\'s own '
            'applied edit',
      );
      expect(await db.select(db.pendingEdits).get(), isEmpty);
    },
  );

  test(
    'take-server while offline must not permanently lose server truth',
    () async {
      final db = await _boundDb();
      await seedTrackRow(db, 'u1', title: 'Old', revision: 5);
      // Simulate the state after a prior ONLINE session: the flush 409ed (row
      // conflicted, server at revision 9) and the same session's `/changes`
      // pull already upserted the server truth locally and advanced the
      // watermark past 9 — so no future pull will ever re-send this track.
      await db.customStatement(
        "UPDATE trackmetadata SET title = 'Server' WHERE uuid_id = 'u1'",
      );
      await db.customStatement(
        "UPDATE tracks SET revision = 9 WHERE uuid_id = 'u1'",
      );
      await db.customStatement(
        'INSERT INTO pending_edits (uuid_id, values_json, write_mode, '
        'base_revision, status, server_revision, original_values_json, '
        'updated_at) VALUES '
        '(\'u1\', \'{"title":"Mine"}\', \'db_only\', 5, \'conflicted\', 9, '
        '\'{"title":"Old"}\', 0)',
      );
      final offlineOutbox = _container(
        db,
        offline: true,
        onPatch: (_) async => _ok(),
      ).read(editOutboxProvider);

      await offlineOutbox.resolveTakeServer('u1');

      // Offline, the authoritative refetch cannot run: the already-synced
      // server truth must not be reverted to the stale pre-edit snapshot, and
      // the resolution must survive as a retryable marker.
      final titleOffline =
          (await db
                  .customSelect(
                    "SELECT title FROM trackmetadata WHERE uuid_id = 'u1'",
                  )
                  .getSingle())
              .read<String>('title');
      expect(
        titleOffline,
        'Server',
        reason: 'take-server offline reverted to the stale pre-edit snapshot',
      );
      final marker = await db.select(db.pendingEdits).getSingle();
      expect(
        marker.status,
        'take_server',
        reason:
            'the resolution was dropped — nothing would ever reconcile '
            'this track back to server truth',
      );

      // Reconnect: the next sync finishes the deferred resolution via the
      // single-track refetch (the server has meanwhile moved to rev 10, which
      // proves the value came from the refetch, not local state).
      final online = _container(
        db,
        onPatch: (_) async => _ok(),
        onGetTrack: (_) async =>
            _trackResponse(title: 'ServerV2', revision: 10),
      );
      await online.read(trackSyncProvider.notifier).sync();

      final titleOnline =
          (await db
                  .customSelect(
                    "SELECT title FROM trackmetadata WHERE uuid_id = 'u1'",
                  )
                  .getSingle())
              .read<String>('title');
      expect(titleOnline, 'ServerV2');
      expect(await db.select(db.pendingEdits).get(), isEmpty);
    },
  );

  test(
    're-editing a track with an outstanding take-server marker starts fresh',
    () async {
      final db = await _boundDb();
      await seedTrackRow(
        db,
        'u1',
        title: 'Mine',
        revision: 5,
      ); // optimistic value lingers
      // A take-server resolution made offline: the refetch couldn't run, so the
      // marker survives. Its values/base belong to the batch the user DISCARDED.
      await db.customStatement(
        'INSERT INTO pending_edits (uuid_id, values_json, write_mode, '
        'base_revision, status, original_values_json, updated_at) VALUES '
        '(\'u1\', \'{"title":"Mine"}\', \'db_and_master\', 5, \'take_server\', '
        '\'{"title":"Old"}\', 0)',
      );
      final outbox = _container(
        db,
        offline: true,
        onPatch: (_) async => _ok(),
      ).read(editOutboxProvider);

      // The user edits the track again while the marker is outstanding.
      await outbox.enqueue(
        uuidId: 'u1',
        edit: const MetadataEdit.empty().set('artist', 'NewArtist'),
        writeMode: EditWriteMode.dbOnly,
        baseRevision: 9,
      );

      // The new batch must not resurrect the discarded values, inherit the
      // discarded batch's write mode, or coalesce onto its stale base.
      final row = await db.select(db.pendingEdits).getSingle();
      expect(row.status, 'pending');
      expect(
        jsonDecode(row.valuesJson),
        {'artist': 'NewArtist'},
        reason:
            'values the user explicitly discarded via take-server were '
            'coalesced into their new edit',
      );
      expect(
        row.baseRevision,
        9,
        reason: 'the new edit coalesced onto the discarded batch\'s stale base',
      );
      expect(
        row.writeMode,
        'db_only',
        reason:
            'the discarded batch\'s master-write escalation leaked into '
            'the new batch',
      );
    },
  );

  test('re-editing a track with a rejected edit starts fresh', () async {
    final db = await _boundDb();
    await seedTrackRow(db, 'u1', title: 'Mine', revision: 5);
    // A permanently-rejected batch: the optimistic write was already
    // reverted, but the row itself (with its stale, refused values) is left
    // around as a visible rejection until dismissed.
    await db.customStatement(
      'INSERT INTO pending_edits (uuid_id, values_json, write_mode, '
      'base_revision, status, rejection_reason, original_values_json, '
      'updated_at) VALUES '
      '(\'u1\', \'{"title":null,"artist":null}\', \'db_and_master\', 5, '
      '\'rejected\', \'empty edit\', \'{"title":"Old","artist":"OldA"}\', 0)',
    );
    final outbox = _container(
      db,
      offline: true,
      onPatch: (_) async => _ok(),
    ).read(editOutboxProvider);

    // The user makes an unrelated edit on the same track.
    await outbox.enqueue(
      uuidId: 'u1',
      edit: const MetadataEdit.empty().set('album', 'Greatest Hits'),
      writeMode: EditWriteMode.dbOnly,
      baseRevision: 9,
    );

    final row = await db.select(db.pendingEdits).getSingle();
    expect(row.status, 'pending');
    expect(
      jsonDecode(row.valuesJson),
      {'album': 'Greatest Hits'},
      reason:
          'the rejected batch\'s discarded title/artist:null values '
          'were coalesced into a save the user never made',
    );
    expect(row.baseRevision, 9);
    expect(
      row.writeMode,
      'db_only',
      reason:
          'the rejected batch\'s master-write escalation leaked into '
          'the new edit',
    );
  });

  test(
    'resolveTakeServer marker write cannot be raced by a concurrent enqueue',
    () async {
      final db = await _boundDb();
      await seedTrackRow(db, 'u1', title: 'Mine', revision: 5);
      await db.customStatement(
        'INSERT INTO pending_edits (uuid_id, values_json, write_mode, '
        'base_revision, status, server_revision, original_values_json, '
        'updated_at) VALUES '
        '(\'u1\', \'{"title":"Mine"}\', \'db_only\', 5, \'conflicted\', 9, '
        '\'{"title":"Old"}\', 0)',
      );
      final outbox = _container(
        db,
        onPatch: (_) async => _ok(),
        onGetTrack: (_) async => _trackResponse(title: 'Server', revision: 9),
      ).read(editOutboxProvider);

      // Fire both without awaiting between them: resolveTakeServer's marker
      // write and enqueue's read-modify-write both go through the shared
      // mutex, so enqueue's mutex.run() call (issued second, in this
      // synchronous order) is queued behind resolveTakeServer's, and so must
      // observe the marker already written.
      final resolve = outbox.resolveTakeServer('u1');
      final enqueueFuture = outbox.enqueue(
        uuidId: 'u1',
        edit: const MetadataEdit.empty().set('album', 'NewAlbum'),
        writeMode: EditWriteMode.dbOnly,
        baseRevision: 9,
      );
      await enqueueFuture;
      await resolve;

      final rows = await db.select(db.pendingEdits).get();
      expect(rows, hasLength(1));
      expect(
        jsonDecode(rows.single.valuesJson),
        {'album': 'NewAlbum'},
        reason:
            'enqueue coalesced onto the pre-marker conflicted row '
            'instead of observing the take_server marker already written',
      );
      expect(
        rows.single.baseRevision,
        9,
        reason:
            'enqueue rebased onto the stale conflicted batch instead of '
            'starting fresh',
      );
    },
  );

  test(
    'retryTakeServerResolutions rebuilds parent FTS once, not per row',
    () async {
      final db = _CountingDb();
      addTearDown(db.close);
      await seedTestBinding(db);
      await seedTrackRow(db, 'u1', title: 'Mine', revision: 5);
      await seedTrackRow(db, 'u2', title: 'Yours', revision: 5);
      await db.customStatement(
        'INSERT INTO pending_edits (uuid_id, values_json, write_mode, '
        'base_revision, status, original_values_json, updated_at) VALUES '
        '(\'u1\', \'{"title":"Mine"}\', \'db_only\', 5, \'take_server\', '
        '\'{"title":"Old1"}\', 0), '
        '(\'u2\', \'{"title":"Yours"}\', \'db_only\', 5, \'take_server\', '
        '\'{"title":"Old2"}\', 0)',
      );
      final outbox = _container(
        db,
        onPatch: (_) async => _ok(),
        onGetTrack: (uuid) async =>
            _trackResponse(uuid: uuid, title: 'Server$uuid', revision: 9),
      ).read(editOutboxProvider);

      await outbox.retryTakeServerResolutions();

      expect(await db.select(db.pendingEdits).get(), isEmpty);
      expect(
        db.parentFtsRebuilds,
        1,
        reason:
            'each queued take-server row triggered its own redundant '
            'parent-FTS rebuild instead of one rebuild for the whole batch',
      );
    },
  );

  test(
    'take-server marker reaping must not race a concurrent re-edit',
    () async {
      final db = await _boundDb();
      await seedTrackRow(db, 'u1', title: 'Mine', revision: 5);
      await db.customStatement(
        'INSERT INTO pending_edits (uuid_id, values_json, write_mode, '
        'base_revision, status, original_values_json, updated_at) VALUES '
        '(\'u1\', \'{"title":"Mine"}\', \'db_only\', 5, \'take_server\', '
        '\'{"title":"Old"}\', 0)',
      );
      // Gate the single-track GET so the refetch holds the edit-sync mutex
      // while we queue a concurrent enqueue behind it.
      final getArrived = Completer<void>();
      final releaseGet = Completer<void>();
      final container = _container(
        db,
        onPatch: (_) async => _ok(),
        onGetTrack: (_) async {
          if (!getArrived.isCompleted) getArrived.complete();
          await releaseGet.future;
          return _trackResponse(title: 'Server', revision: 9);
        },
      );
      final outbox = container.read(editOutboxProvider);

      // The post-sync retry starts the refetch (mutex held during the GET)...
      final retry = outbox.retryTakeServerResolutions();
      await getArrived.future;
      // ...and the user re-edits the same track meanwhile. A real enqueue
      // queues behind the mutex and can land in the microtask window between
      // the refetch releasing the mutex and the marker delete executing —
      // which side wins is scheduler-dependent, so pin the losing-side state
      // directly: by the time the reap runs, the row is a fresh pending edit,
      // not the marker anymore.
      await db.customStatement(
        'UPDATE pending_edits SET values_json = \'{"artist":"NewArtist"}\', '
        'write_mode = \'db_only\', base_revision = 9, status = \'pending\' '
        'WHERE uuid_id = \'u1\'',
      );
      releaseGet.complete();
      await retry;

      // The fresh edit must survive the marker reap intact — deleting it here
      // silently discards a save the user was already told succeeded.
      final rows = await db.select(db.pendingEdits).get();
      expect(
        rows,
        hasLength(1),
        reason: 'the take-server reap deleted the user\'s fresh edit',
      );
      expect(rows.single.status, 'pending');
      expect(jsonDecode(rows.single.valuesJson), {'artist': 'NewArtist'});
      expect(rows.single.baseRevision, 9);
    },
  );

  test('flush is a no-op while offline', () async {
    final db = await _boundDb();
    await seedTrackRow(db, 'u1', revision: 5);
    final outbox = _container(
      db,
      offline: true,
      onPatch: (_) async => _ok(),
    ).read(editOutboxProvider);

    await outbox.enqueue(
      uuidId: 'u1',
      edit: const MetadataEdit.empty().set('title', 'A'),
      writeMode: EditWriteMode.dbOnly,
      baseRevision: 5,
    );
    await outbox.flush();

    expect(_patchCalls, isEmpty);
    expect(await db.select(db.pendingEdits).get(), hasLength(1));
  });

  // The outbox's network flush waits for a verified connection, and every state
  // write is fenced by the session binding, so an answer or edit that outlives
  // a reset (or a re-bind) changes nothing in the new store and is never sent
  // to another server.
  group('fenced by the session binding (SC-01)', () {
    Future<
      ({AppDatabase db, Completer<http.Response> answer, Future<void> flush})
    >
    flushInFlight() async {
      final db = await _boundDb();
      await seedTrackRow(db, 'u1', title: 'Old', revision: 5);
      final patchEntered = Completer<void>();
      final answer = Completer<http.Response>();
      final outbox = _container(
        db,
        onPatch: (_) {
          patchEntered.complete(); // the request is recorded by now
          return answer.future;
        },
      ).read(editOutboxProvider);
      await outbox.enqueue(
        uuidId: 'u1',
        edit: const MetadataEdit.empty().set('title', 'Mine'),
        writeMode: EditWriteMode.dbOnly,
        baseRevision: 5,
      );
      final flush = outbox.flush();
      await patchEntered.future;
      expect(_patchCalls, hasLength(1), reason: 'the PATCH is in flight');
      return (db: db, answer: answer, flush: flush);
    }

    Future<({String status, int revision, String title})> state(
      AppDatabase db,
    ) async {
      final row = await db.select(db.pendingEdits).getSingle();
      final revision =
          (await db
                  .customSelect(
                    "SELECT revision FROM tracks WHERE uuid_id = 'u1'",
                  )
                  .getSingle())
              .read<int>('revision');
      final title =
          (await db
                  .customSelect(
                    "SELECT title FROM trackmetadata WHERE uuid_id = 'u1'",
                  )
                  .getSingle())
              .read<String>('title');
      return (status: row.status, revision: revision, title: title);
    }

    final answers = <String, http.Response Function()>{
      '200': _ok,
      '409': () => _conflict(9),
      '404': () => http.Response(
        '{"detail":"Track not found"}',
        404,
        headers: {'content-type': 'application/json'},
      ),
      '410': () => http.Response(
        '{"detail":"gone"}',
        410,
        headers: {'content-type': 'application/json'},
      ),
      '422': () => http.Response(
        jsonEncode({'detail': 'locked field'}),
        422,
        headers: {'content-type': 'application/json'},
      ),
      '413': () => http.Response(
        jsonEncode({
          'detail': {'error': 'request_too_large', 'retryable': false},
        }),
        413,
        headers: {'content-type': 'application/json'},
      ),
    };

    for (final entry in answers.entries) {
      test(
        'a ${entry.key} that lands after the reset fence changes nothing',
        () async {
          final f = await flushInFlight();
          late final ({String status, int revision, String title}) before;
          try {
            before = await state(f.db);
            await ServerBindingRepository(f.db).fence();
          } finally {
            f.answer.complete(entry.value());
            await f.flush;
          }
          expect(await state(f.db), before);
        },
      );
    }

    test('review: a flush holding a pre-fence token sends nothing', () async {
      final db = await _boundDb();
      await seedTrackRow(db, 'u1', title: 'Old', revision: 5);
      final container = _container(db, onPatch: (_) async => _ok());
      final outbox = container.read(editOutboxProvider);
      await outbox.enqueue(
        uuidId: 'u1',
        edit: const MetadataEdit.empty().set('title', 'Mine'),
        writeMode: EditWriteMode.dbOnly,
        baseRevision: 5,
      );
      // The token the flush takes: the real gate's verified one.
      final token = await container
          .read(serverBindingGateProvider)
          .awaitVerified();
      expect(_patchCalls, isEmpty);
      // The flush took its token, then waited on the edit mutex while the
      // reset fence committed (the sheet said these edits will be lost).
      await ServerBindingRepository(db).fence();
      await outbox.flushLocked(bindingToken: token);
      expect(_patchCalls, isEmpty, reason: 'no PATCH after the fence');
      expect((await db.select(db.pendingEdits).get()).single.status, 'pending');
    });

    test('a 200 that lands after a re-bind changes nothing', () async {
      final f = await flushInFlight();
      late final ({String status, int revision, String title}) before;
      try {
        before = await state(f.db);
        await ServerBindingRepository(f.db).fence();
        await seedTestBinding(f.db); // the rebuilt scope's provisional row
      } finally {
        f.answer.complete(_ok());
        await f.flush;
      }
      expect(await state(f.db), before);
    });

    test(
      'flush waits for a verified connection before its first request',
      () async {
        final db = await _boundDb();
        await seedTrackRow(db, 'u1', revision: 5);
        final gate = _HeldGate(db);
        addTearDown(gate.release);
        final outbox = _container(
          db,
          gate: gate,
          onPatch: (_) async => _ok(),
        ).read(editOutboxProvider);
        await outbox.enqueue(
          uuidId: 'u1',
          edit: const MetadataEdit.empty().set('title', 'Mine'),
          writeMode: EditWriteMode.dbOnly,
          baseRevision: 5,
        );
        final flush = outbox.flush();
        await Future.any([gate.awaitEntered.future, flush]);
        expect(
          gate.awaitEntered.isCompleted,
          isTrue,
          reason: 'the flush waits for a verified connection',
        );
        expect(_patchCalls, isEmpty, reason: 'no connection verified yet');

        final connection = gate.startConnection('http://localhost:8000');
        await gate.probeEntered.future;
        expect(_patchCalls, isEmpty, reason: 'the server is being probed');
        gate.probeAnswer.complete(const ServerIdentity('inst-1'));
        await connection;
        await flush;
        expect(_patchCalls, hasLength(1));
        expect(await db.select(db.pendingEdits).get(), isEmpty);
      },
    );

    // The 409 "already applied" resolution (the server holds the user's own
    // values) is fenced too.
    test(
      'a 409 resolved as already applied after the fence changes nothing',
      () async {
        final db = await _boundDb();
        await seedTrackRow(db, 'u1', title: 'Old', revision: 5);
        final getEntered = Completer<void>();
        final serverTruth = Completer<http.Response>();
        final outbox = _container(
          db,
          onPatch: (_) async => _conflict(9),
          onGetTrack: (_) {
            getEntered.complete(); // the comparison read has begun
            return serverTruth.future;
          },
        ).read(editOutboxProvider);
        await outbox.enqueue(
          uuidId: 'u1',
          edit: const MetadataEdit.empty().set('title', 'Mine'),
          writeMode: EditWriteMode.dbOnly,
          baseRevision: 5,
        );
        final flush = outbox.flush();
        await getEntered.future;
        expect(_patchCalls, hasLength(1), reason: 'the 409 came first');
        late final ({String status, int revision, String title}) before;
        try {
          before = await state(db);
          await ServerBindingRepository(db).fence();
        } finally {
          serverTruth.complete(_trackResponse(title: 'Mine', revision: 9));
          await flush;
        }
        expect(await state(db), before);
      },
    );

    // A flush waiting for a verified connection never holds the edit mutex, so
    // editing keeps working meanwhile.
    test(
      'editing is not blocked while a flush waits for verification',
      () async {
        final db = await _boundDb();
        await seedTrackRow(db, 'u1', revision: 5);
        final gate = _HeldGate(db);
        addTearDown(gate.release);
        final outbox = _container(
          db,
          gate: gate,
          onPatch: (_) async => _ok(),
        ).read(editOutboxProvider);
        final flush = outbox.flush(); // waits on the unverified gate
        await Future.any([gate.awaitEntered.future, flush]);
        expect(
          gate.awaitEntered.isCompleted,
          isTrue,
          reason: 'the flush waits for a verified connection',
        );
        // The gate never verifies here: an edit that waited for it would
        // never finish.
        await outbox.enqueue(
          uuidId: 'u1',
          edit: const MetadataEdit.empty().set('title', 'Mine'),
          writeMode: EditWriteMode.dbOnly,
          baseRevision: 5,
        );
        expect(await db.select(db.pendingEdits).get(), hasLength(1));
        expect(_patchCalls, isEmpty);
        gate.dispose();
        await flush;
      },
    );

    test('an edit made once the binding is gone writes nothing', () async {
      final db = await _boundDb();
      await seedTrackRow(db, 'u1', title: 'Old', revision: 5);
      final outbox = _container(
        db,
        onPatch: (_) async => _ok(),
      ).read(editOutboxProvider);
      await ServerBindingRepository(db).fence();
      await expectLater(
        outbox.enqueue(
          uuidId: 'u1',
          edit: const MetadataEdit.empty().set('title', 'Mine'),
          writeMode: EditWriteMode.dbOnly,
          baseRevision: 5,
        ),
        throwsA(isA<BindingFencedException>()),
      );
      expect(await db.select(db.pendingEdits).get(), isEmpty);
      final title =
          (await db
                  .customSelect(
                    "SELECT title FROM trackmetadata WHERE uuid_id = 'u1'",
                  )
                  .getSingle())
              .read<String>('title');
      expect(title, 'Old');
    });

    test('resolutions made once the binding is gone change nothing', () async {
      final db = await _boundDb();
      await seedTrackRow(db, 'u1', revision: 5);
      await db.customStatement(
        'INSERT INTO pending_edits (uuid_id, values_json, write_mode, '
        'base_revision, status, server_revision, updated_at) VALUES '
        "('u1', '{\"title\":\"Mine\"}', 'db_only', 5, 'conflicted', 9, 0)",
      );
      final outbox = _container(
        db,
        onPatch: (_) async => _ok(),
      ).read(editOutboxProvider);
      await ServerBindingRepository(db).fence();
      final before = (await db.select(db.pendingEdits).getSingle()).toJson();
      for (final resolve in <Future<void> Function()>[
        () => outbox.resolveKeepMine('u1'),
        () => outbox.resolveTakeServer('u1'),
        () => outbox.dismissRejected('u1'),
      ]) {
        await expectLater(resolve(), throwsA(isA<BindingFencedException>()));
      }
      expect((await db.select(db.pendingEdits).getSingle()).toJson(), before);
      expect(_patchCalls, isEmpty);
    });
  });
  // The server answers a PATCH of a track whose deletion is pending with a
  // retryable 409 `track_pending_deletion` (no `current_revision`). That is
  // "wait a moment", not a revision conflict: the edit stays pending and is
  // sent again at the next flush, no conflict prompt, no self-resolve read.
  // Once the tombstone syncs, the tombstone rule rejects it without a PATCH.
  group('8B.2b: a 409 for a track being deleted', () {
    http.Response pendingDeletion() => http.Response(
      jsonEncode({
        'detail': {
          'error': 'track_pending_deletion',
          'message': 'This track is being deleted.',
          'retryable': true,
        },
      }),
      409,
      headers: {'content-type': 'application/json'},
    );

    test('leaves the edit pending with its base and values; the next flush '
        'sends it again', () async {
      final db = await _boundDb();
      await seedTrackRow(db, 'u1', revision: 5);
      var answer = pendingDeletion();
      var trackReads = 0;
      final outbox = _container(
        db,
        onPatch: (_) async => answer,
        onGetTrack: (uuid) async {
          trackReads++;
          return _trackResponse(uuid: uuid, title: 'Server');
        },
      ).read(editOutboxProvider);
      await outbox.enqueue(
        uuidId: 'u1',
        edit: const MetadataEdit.empty().set('title', 'A'),
        writeMode: EditWriteMode.dbOnly,
        baseRevision: 5,
      );

      await outbox.flush();

      final row = await db.select(db.pendingEdits).getSingle();
      expect(
        (row.status, row.baseRevision, row.serverRevision),
        ('pending', 5, null),
      );
      expect(jsonDecode(row.valuesJson), {'title': 'A'});
      expect(trackReads, 0, reason: 'not a conflict: nothing to compare');
      expect(await db.pendingEditCounts(), (
        pending: 1,
        conflicted: 0,
        rejected: 0,
      ));
      final title = await db
          .customSelect("SELECT title FROM trackmetadata WHERE uuid_id='u1'")
          .getSingle();
      expect(title.read<String>('title'), 'A', reason: 'the edit is kept');

      answer = _ok(); // the deletion was rolled back
      await outbox.flush();
      expect(_patchCalls, hasLength(2));
      expect(_patchCalls.last.body['base_revision'], 5);
      expect(await db.select(db.pendingEdits).get(), isEmpty);
    });

    test('a revision conflict still becomes a conflict', () async {
      final db = await _boundDb();
      await seedTrackRow(db, 'u1', revision: 5);
      final outbox = _container(
        db,
        onPatch: (_) async => _conflict(9),
        onGetTrack: (uuid) async => _trackResponse(uuid: uuid, title: 'Server'),
      ).read(editOutboxProvider);
      await outbox.enqueue(
        uuidId: 'u1',
        edit: const MetadataEdit.empty().set('title', 'A'),
        writeMode: EditWriteMode.dbOnly,
        baseRevision: 5,
      );
      await outbox.flush();
      final row = await db.select(db.pendingEdits).getSingle();
      expect((row.status, row.serverRevision), ('conflicted', 9));
    });
  });
  // A tombstone can turn a conflicted row into `rejected` while the conflict
  // sheet is open; a later "Take server" must not overwrite that rejection
  // (only a conflicted row can be resolved).
  test('8B.2b review: Take server on a row a tombstone already rejected '
      'keeps the rejection', () async {
    final db = await _boundDb();
    await seedTrackRow(db, 'u1', revision: 5);
    final outbox = _container(
      db,
      onPatch: (_) async => _ok(),
    ).read(editOutboxProvider);
    await db.customStatement(
      "INSERT INTO pending_edits (uuid_id, values_json, write_mode, "
      "base_revision, status, rejection_reason, updated_at) VALUES "
      "('u1', '{\"title\":\"A\"}', 'db_only', 5, 'rejected', "
      "'Track no longer exists on the server', 1)",
    );

    await outbox.resolveTakeServer('u1');

    final row = await db.select(db.pendingEdits).getSingleOrNull();
    expect(
      (row?.status, row?.rejectionReason),
      ('rejected', 'Track no longer exists on the server'),
    );
  });

  test('a database_busy edit stays pending after the client retries and is '
      'sent again at the next flush', () async {
    final db = await _boundDb();
    await seedTrackRow(db, 'u1', revision: 5);
    var answer = http.Response(
      jsonEncode({
        'detail': {
          'error': databaseBusyCode,
          'message': 'The server is busy. Try again in a moment.',
          'retryable': true,
          'retry_after_s': 1,
        },
      }),
      503,
      headers: {'content-type': 'application/json', 'retry-after': '1'},
    );
    var trackReads = 0;
    final outbox = _container(
      db,
      onPatch: (_) async => answer,
      onGetTrack: (uuid) async {
        trackReads++;
        return _trackResponse(uuid: uuid);
      },
    ).read(editOutboxProvider);
    await outbox.enqueue(
      uuidId: 'u1',
      edit: const MetadataEdit.empty().set('title', 'A'),
      writeMode: EditWriteMode.dbOnly,
      baseRevision: 5,
    );

    await outbox.flush();

    expect(
      _patchCalls.length,
      greaterThan(1),
      reason: 'the client retried the 503 before giving up',
    );
    final sentFirst = _patchCalls.length;
    final row = await db.select(db.pendingEdits).getSingle();
    expect(
      (row.status, row.baseRevision, row.serverRevision),
      ('pending', 5, null),
    );
    expect(jsonDecode(row.valuesJson), {'title': 'A'});
    expect(trackReads, 0, reason: 'not a conflict: nothing to compare');
    final title = await db
        .customSelect("SELECT title FROM trackmetadata WHERE uuid_id='u1'")
        .getSingle();
    expect(title.read<String>('title'), 'A', reason: 'the edit is kept');

    answer = _ok(); // the database is free again
    await outbox.flush();
    expect(_patchCalls.length, sentFirst + 1);
    expect(_patchCalls.last.body['base_revision'], 5);
    expect(_patchCalls.last.body['title'], 'A');
    expect(await db.select(db.pendingEdits).get(), isEmpty);
  });
}
