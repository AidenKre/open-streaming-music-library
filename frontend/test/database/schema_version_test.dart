// The app database's schema version.
// Schema history was reset before the first release: version 1 is the
// baseline and no database from before the reset is upgraded. This file
// proves, through production initialisation on real database files:
//  * another stored version (2, 8) is refused and the file is not written;
//  * the place for upgrade steps still works: a test subclass at version 2
//    with one fake step upgrades a version-1 file, and a step that fails
//    leaves the file exactly as it was (one transaction, version included);
//  * a fresh install is version 1 with every table, index, trigger and search
//    table, and a second open changes nothing.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';

import '../helpers/test_database.dart';
import 'schema_indexes.dart';

Future<List<Map<String, Object?>>> _rows(
  GeneratedDatabase db,
  String sql,
) async => [for (final r in await db.customSelect(sql).get()) r.data];

Future<int> _version(GeneratedDatabase db) async =>
    (await _rows(db, 'PRAGMA user_version')).single.values.single! as int;

/// [sql] with one space per run of white space.
String _oneSpaced(String sql) => sql.replaceAll(RegExp(r'\s+'), ' ').trim();

/// Every schema object, SQL whitespace-normalised, ordered by type and name.
Future<List<(String, String, String, String?)>> _schema(
  GeneratedDatabase db,
) async => [
  for (final r in await _rows(
    db,
    'SELECT type, name, tbl_name, sql FROM sqlite_master ORDER BY type, name',
  ))
    (
      r['type']! as String,
      r['name']! as String,
      r['tbl_name']! as String,
      r['sql'] == null ? null : _oneSpaced(r['sql']! as String),
    ),
];

/// Every row of every ordinary table (FTS and sqlite internals excluded),
/// order-independent.
Future<Map<String, List<String>>> _allRows(GeneratedDatabase db) async {
  final tables = [
    for (final r in await _rows(
      db,
      "SELECT name FROM sqlite_master WHERE type = 'table' "
      "AND name NOT LIKE 'sqlite_%' AND name NOT LIKE 'fts_%' ORDER BY name",
    ))
      r['name']! as String,
  ];
  return {
    for (final t in tables)
      t: [for (final r in await _rows(db, 'SELECT * FROM "$t"')) jsonEncode(r)]
        ..sort(),
  };
}

/// Opens a database file without migrating or writing it. The file's stored
/// version must equal [version]; any other version makes the probe refuse to
/// open, so a probe that opens has also confirmed the stored version.
class _Probe extends GeneratedDatabase {
  _Probe(super.executor, this.version);

  final int version;

  @override
  int get schemaVersion => version;

  @override
  Iterable<TableInfo<Table, dynamic>> get allTables => const [];

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (_) async => throw StateError('probe: the file has no database'),
    onUpgrade: (_, from, to) async =>
        throw StateError('probe: the file is at version $from, not $to'),
  );
}

/// What a file holds: its stored version, its schema and its rows.
typedef _FileState = (
  int,
  List<(String, String, String, String?)>,
  Map<String, List<String>>,
);

Future<_FileState> _stateOf(File file, {required int version}) async {
  final probe = _Probe(NativeDatabase(file), version);
  try {
    return (await _version(probe), await _schema(probe), await _allRows(probe));
  } finally {
    await probe.close();
  }
}

/// A test subclass one version ahead of the app, with one fake step.
class _NextVersionDb extends AppDatabase {
  _NextVersionDb(super.e, this.step, {this.failBeforeOpen = false});

  final OnUpgrade step;

  /// Fails the open after the production onUpgrade has returned, before
  /// drift writes the version itself.
  final bool failBeforeOpen;

  @override
  int get schemaVersion => 2;

  @override
  OnUpgrade get upgradeSteps => step;

  @override
  MigrationStrategy get migration {
    final production = super.migration;
    if (!failBeforeOpen) return production;
    return MigrationStrategy(
      onCreate: production.onCreate,
      onUpgrade: production.onUpgrade,
      beforeOpen: (_) async => throw StateError('beforeOpen failed'),
    );
  }
}

/// The app's own database (version 1) creating a new file, made to fail at
/// one point of the creation: at the first statement that starts with
/// [failOn], or after the production onCreate has returned, before drift
/// writes the version itself ([failBeforeOpen]).
class _FailingCreationDb extends AppDatabase {
  _FailingCreationDb(super.e, {this.failOn, this.failBeforeOpen = false});

  final String? failOn;
  final bool failBeforeOpen;

  @override
  Future<void> customStatement(String statement, [List<dynamic>? args]) async {
    if (failOn != null && statement.trimLeft().startsWith(failOn!)) {
      throw StateError('creation failed at `$failOn`');
    }
    await super.customStatement(statement, args);
  }

  @override
  MigrationStrategy get migration {
    final production = super.migration;
    if (!failBeforeOpen) return production;
    return MigrationStrategy(
      onCreate: production.onCreate,
      onUpgrade: production.onUpgrade,
      beforeOpen: (_) async => throw StateError('beforeOpen failed'),
    );
  }
}

/// Runs [statements] on the file as it is, then reads its stored version and
/// the names of its schema objects. Nothing is created or migrated: the open
/// that follows is a [_Probe], which refuses a file at version 0 and opens a
/// version-1 file without writing it.
Future<(int, Set<String>)> _rawFile(
  File file, [
  List<String> statements = const [],
]) async {
  late int version;
  late Set<String> names;
  final probe = _Probe(
    NativeDatabase(
      file,
      setup: (raw) {
        for (final s in statements) {
          raw.execute(s);
        }
        version = raw.userVersion;
        names = {
          for (final r in raw.select('SELECT name FROM sqlite_master'))
            r['name']! as String,
        };
      },
    ),
    1,
  );
  try {
    await probe.customSelect('SELECT 1').get();
  } on StateError {
    // The probe refuses a file at version 0; the reads above already ran.
  } finally {
    await probe.close();
  }
  return (version, names);
}

Future<void> _seed(AppDatabase db) async {
  Future<void> exec(String sql) => db.customStatement(sql);
  await exec("INSERT INTO artists (id, name) VALUES (1, 'Artist')");
  await exec(
    'INSERT INTO albums (id, name, artist_id, year, is_single_grouping) '
    "VALUES (1, 'Album', 1, 2001, 0)",
  );
  await exec(
    'INSERT INTO tracks (uuid_id, file_path, created_at, last_updated, '
    "revision) VALUES ('u1', '/dl/u1.flac', 10, 20, 7)",
  );
  await exec(
    'INSERT INTO trackmetadata (uuid_id, title, artist, album, album_artist, '
    'artist_id, album_id, year, genre, codec, duration, bitrate_kbps, '
    'sample_rate_hz, channels, has_album_art) VALUES '
    "('u1', 'title-u1', 'Artist', 'Album', NULL, 1, 1, 2001, 'Rock', 'flac', "
    '210.5, NULL, 48000, 2, 0)',
  );
  await exec("INSERT INTO sync_cursors (stream, value) VALUES ('catalog', 42)");
}

/// A fresh install on disk (created by production onCreate) with a few rows.
Future<File> _installedFile(Directory dir) async {
  final file = File('${dir.path}/app.db');
  final db = AppDatabase(fileExecutor(file));
  await _seed(db);
  await db.close();
  return file;
}

/// Writes [version] into the file's header before drift reads it, whatever
/// the file held.
Future<void> _stamp(File file, int version) async {
  final probe = _Probe(
    NativeDatabase(file, setup: (raw) => raw.userVersion = version),
    version,
  );
  await probe.customSelect('SELECT 1').get();
  await probe.close();
}

// ── Independent fixtures (taken from the last exported schema snapshot,
// the FTS DDL and the trigger DDL; not read from the table classes) ───────

const _tables = {
  'artists',
  'albums',
  'tracks',
  'trackmetadata',
  'queue_sessions',
  'queue_session_items',
  'queue_session_play_order',
  'pending_edits',
  'pending_batch_tracks',
  'server_binding',
  'sync_cursors',
  'history_events',
  'local_counters',
  'history_sync_failures',
  'history_conflict_archive',
  'active_listens',
  'durable_submissions',
  'upload_intents',
  'upload_runs',
  'owned_file_cleanup',
  'upload_digest_cache',
};

const _searchTables = {'fts_tracks', 'fts_artists', 'fts_albums'};

/// (trigger, table).
const _triggers = {
  ('history_content', 'history_events'),
  ('catalog_attribution_insert', 'trackmetadata'),
  ('catalog_attribution_delete', 'trackmetadata'),
  ('catalog_attribution_update', 'trackmetadata'),
};

/// (name, notnull, pk) per column, in declaration order.
const _submissionColumns = [
  ('operation_uuid', 1, 1),
  ('kind', 1, 0),
  ('local_binding_id', 1, 0),
  ('frozen_body_json', 0, 0),
  ('state', 1, 0),
  ('receipt_json', 0, 0),
  ('error_code', 0, 0),
  ('created_at', 1, 0),
  ('updated_at', 1, 0),
  ('end_dealt_with', 1, 0),
];

const _intentColumns = [
  ('item_uuid', 1, 1),
  ('batch_uuid', 1, 0),
  ('parent_item_uuid', 0, 0),
  ('selection_index', 1, 0),
  ('display_name', 1, 0),
  ('expected_sha256', 0, 0),
  ('expected_length', 0, 0),
  ('last_state', 1, 0),
  ('last_error_code', 0, 0),
  ('operation_uuid', 0, 0),
  ('transfer_operation_uuid', 0, 0),
  ('review_generation', 0, 0),
  ('draft_json', 0, 0),
  ('local_binding_id', 1, 0),
  ('created_at', 1, 0),
  ('updated_at', 1, 0),
  ('run_id', 0, 0),
  ('source_path', 0, 0),
  ('source_mtime_ms', 0, 0),
  ('last_error_retryable', 0, 0),
  ('dismissed', 1, 0),
];

const _runColumns = [
  ('run_id', 1, 1),
  ('local_binding_id', 1, 0),
  ('kind', 1, 0),
  ('label', 1, 0),
  ('root_path', 0, 0),
  ('auto_import', 1, 0),
  ('state', 1, 0),
  ('files_found', 0, 0),
  ('bytes_found', 0, 0),
  ('files_prepared', 0, 0),
  ('already_on_server', 0, 0),
  ('left_out', 0, 0),
  ('not_sent_limit', 0, 0),
  ('created_at', 1, 0),
  ('updated_at', 1, 0),
];

const _cleanupColumns = [
  ('id', 1, 1),
  ('path', 1, 0),
  ('root_kind', 1, 0),
  ('size', 0, 0),
  ('mtime', 0, 0),
  ('local_binding_id', 0, 0),
  ('attempts', 1, 0),
  ('last_error', 0, 0),
  ('created_at', 1, 0),
];

Future<List<(String, int, int)>> _columns(
  GeneratedDatabase db,
  String table,
) async => [
  for (final c in await _rows(db, 'PRAGMA table_info($table)'))
    (c['name']! as String, c['notnull']! as int, c['pk']! as int),
];

Future<List<String>> _indexColumns(GeneratedDatabase db, String name) async => [
  for (final r in await _rows(
    db,
    "SELECT name FROM pragma_index_info('$name') ORDER BY seqno",
  ))
    r['name']! as String,
];

Future<Map<String, int>> _notNull(GeneratedDatabase db, String table) async => {
  for (final c in await _rows(db, 'PRAGMA table_info($table)'))
    c['name']! as String: c['notnull']! as int,
};

// ── Helpers of the history-store tests ──────────────────────────────────

Future<int> _counter(AppDatabase db) async {
  final rows = await _rows(
    db,
    "SELECT value FROM local_counters WHERE key = 'history_content'",
  );
  return rows.isEmpty ? 0 : rows.single['value']! as int;
}

TableInfo<Table, dynamic> _table(AppDatabase db, String name) =>
    db.allTables.firstWhere((t) => t.actualTableName == name);

Future<void> _insertEvent(
  AppDatabase db, {
  String uuid = 'e1',
  int pending = 1,
  Object? serverRevision,
}) => db.customStatement(
  'INSERT INTO history_events (event_uuid, kind, entity_type, entity_ref, '
  'occurred_at, seconds_played, track_length, server_revision, received_at, '
  "pending_upload) VALUES ('$uuid', 'play', 'track', 't-1', 1000, 12.5, NULL, "
  "${serverRevision ?? 'NULL'}, NULL, $pending)",
);

// ── Helpers of the submission and cleanup-queue tests ───────────────────

Future<void> _insertSubmission(AppDatabase db, {required String state}) =>
    db.customStatement(
      'INSERT INTO durable_submissions (operation_uuid, kind, '
      'local_binding_id, frozen_body_json, state, created_at, updated_at) '
      "VALUES ('op-1', 'k', 'bind-1', '{\"a\":1}', ?, 1, 1)",
      [state],
    );

Future<void> _insertCleanup(
  AppDatabase db, {
  String path = '/docs/tracks/u1.m4a',
  String rootKind = 'downloads',
}) => db.customStatement(
  'INSERT INTO owned_file_cleanup (path, root_kind, size, mtime, '
  'local_binding_id, created_at) VALUES (?, ?, 3, 1700, ?, 5)',
  [path, rootKind, 'bind-1'],
);

// Of the stored file only the CREATE statements of its tables and indexes are
// compared: drift_dev reads only these when the file has them, not its element
// model. It holds no trigger, view or search table: those are hand-written SQL,
// named by the test "has every table, index, trigger and search table".

const _snapshotPath = 'drift_schemas/default/drift_schema_v1.json';

Map<String, Object?> _readSnapshot() =>
    jsonDecode(File(_snapshotPath).readAsStringSync()) as Map<String, Object?>;

/// A CREATE statement as SQLite keeps it in sqlite_master: one space per run
/// of white space, no `IF NOT EXISTS`, no closing semicolon.
String _normalSql(String sql) => _oneSpaced(sql)
    .replaceFirst(RegExp(r';$'), '')
    .replaceFirstMapped(
      RegExp(r'^CREATE (TABLE|UNIQUE INDEX|INDEX) IF NOT EXISTS '),
      (m) => 'CREATE ${m[1]} ',
    );

/// The CREATE statements of [snapshot] (the decoded stored file), by name.
Map<String, String> _storedObjects(Map<String, Object?> snapshot) => {
  for (final e
      in (snapshot['fixed_sql']! as List).cast<Map<dynamic, dynamic>>())
    for (final s in (e['sql']! as List).cast<Map<dynamic, dynamic>>())
      if (s['dialect'] == 'sqlite')
        e['name']! as String: _normalSql(s['sql']! as String),
};

/// The CREATE statements of the tables and indexes of [db], by name, without
/// SQLite's own objects and the search tables with their shadow tables.
Future<Map<String, String>> _liveObjects(GeneratedDatabase db) async {
  bool search(String name) =>
      _searchTables.any((s) => name == s || name.startsWith('${s}_'));
  return {
    for (final (type, name, table, sql) in await _schema(db))
      if ((type == 'table' || type == 'index') &&
          !name.startsWith('sqlite_') &&
          !search(table))
        name: sql!,
  };
}

void _expectSameAsStored(Map<String, String> live, Map<String, String> stored) {
  expect(stored, isNotEmpty, reason: '$_snapshotPath records no statement');
  expect(
    live,
    stored,
    reason:
        'The app database no longer matches $_snapshotPath, the record of '
        'schema version 1 that the first upgrade step will be generated '
        'against. If you changed lib/database/tables.dart (or database.dart) '
        'on purpose and version 1 has not been released, re-export the file '
        'from frontend/: dart run drift_dev schema dump '
        'lib/database/database.dart drift_schemas/default/ (once version 1 '
        'has shipped, a change needs version 2 and an upgrade step instead).',
  );
}

void _storedSchemaDifferenceTests() {
  group('a difference from the stored schema file fails', () {
    /// Replaces [from] by [to] in the stored statement of [name].
    void change(
      Map<String, String> stored,
      String name,
      String from,
      String to,
    ) {
      expect(stored[name], contains(from), reason: 'fixture: $name');
      stored[name] = stored[name]!.replaceFirst(from, to);
    }

    final cases = <(String, void Function(Map<String, String>), String)>[
      (
        'a changed column',
        (s) => change(s, 'queue_sessions', "DEFAULT 'off'", "DEFAULT 'all'"),
        "at location ['queue_sessions']",
      ),
      (
        'a changed index',
        (s) => change(s, 'idx_genre_nocase', ' COLLATE NOCASE', ''),
        "at location ['idx_genre_nocase']",
      ),
      (
        'a trigger only the file has',
        (s) => s['ghost_trigger'] =
            'CREATE TRIGGER ghost_trigger AFTER DELETE ON tracks '
            'BEGIN SELECT 1; END',
        "is missing map key 'ghost_trigger'",
      ),
      (
        'an index only the database has',
        (s) => s.remove('idx_genre_nocase'),
        "has extra map key 'idx_genre_nocase'",
      ),
    ];

    for (final (what, edit, named) in cases) {
      test('$what is named, with how to write the file again', () async {
        final live = await _liveObjects(testDatabase());
        final stored = _storedObjects(_readSnapshot());
        edit(stored);
        expect(
          () => _expectSameAsStored(live, stored),
          throwsA(
            isA<TestFailure>().having(
              (f) => f.message,
              'message',
              allOf(contains(named), contains('drift_dev schema dump')),
            ),
          ),
        );
      });
    }

    test('a stored file without statements, even beside no tables', () {
      expect(
        () =>
            _expectSameAsStored({}, _storedObjects({'fixed_sql': <Object?>[]})),
        throwsA(isA<TestFailure>()),
      );
    });
  });
}

void main() {
  _storedSchemaDifferenceTests();

  /// A new empty folder for this case only. Its deletion is registered here,
  /// before the case opens a database in it, so it runs after every close
  /// the case registers later (teardowns run in reverse order).
  Future<Directory> newCaseDir() async {
    final dir = await Directory.systemTemp.createTemp('app_schema');
    addTearDown(() => dir.delete(recursive: true));
    return dir;
  }

  // The bytes of one closed fresh install with a few rows, built once (by
  // _installedFile and _seed) the first time a case needs it.
  Future<List<int>>? pristine;

  /// A new copy of that install at `app.db` in [dir], for this case alone.
  Future<File> installedCopy(Directory dir) async {
    final bytes = await (pristine ??= () async {
      final build = await Directory.systemTemp.createTemp('app_schema_image');
      try {
        return await (await _installedFile(build)).readAsBytes();
      } finally {
        await build.delete(recursive: true);
      }
    }());
    final file = File('${dir.path}/app.db');
    await file.writeAsBytes(bytes, flush: true);
    return file;
  }

  group('another stored version is refused', () {
    for (final stored in [2, 8]) {
      test('a file stamped $stored fails to open and is not written', () async {
        final dir = await newCaseDir();
        final file = await installedCopy(dir);
        await _stamp(file, stored);
        final before = await _stateOf(file, version: stored);
        expect(before.$1, stored, reason: 'fixture sanity');
        expect(
          before.$3['trackmetadata'],
          hasLength(1),
          reason: 'fixture sanity',
        );

        final db = AppDatabase(fileExecutor(file));
        // The refusal names both versions and
        // nothing else (no path).
        await expectLater(
          db.customSelect('SELECT 1').get(),
          throwsA(
            isA<DatabaseVersionRefused>()
                .having((e) => e.found, 'found', stored)
                .having((e) => e.expected, 'expected', 1)
                .having((e) => '$e', 'text', isNot(contains(dir.path))),
          ),
        );
        await db.close();

        final after = await _stateOf(file, version: stored);
        expect(after.$1, stored, reason: 'the stored version is unchanged');
        expect(
          after.$2,
          before.$2,
          reason: 'no table, index or trigger changed',
        );
        expect(after.$3, before.$3, reason: 'no row changed');
      });
    }
  });

  group('the place for upgrade steps', () {
    test(
      'a subclass at version 2 runs its one step on a version-1 file',
      () async {
        final file = await installedCopy(await newCaseDir());
        final before = await _stateOf(file, version: 1);
        final calls = <(int, int)>[];
        final db = _NextVersionDb(fileExecutor(file), (m, from, to) async {
          calls.add((from, to));
          await m.database.customStatement(
            'CREATE TABLE fake_v2 (id INTEGER PRIMARY KEY, note TEXT)',
          );
          await m.database.customStatement(
            "INSERT INTO fake_v2 (id, note) VALUES (1, 'step ran')",
          );
        });
        addTearDown(db.close);

        expect(await _version(db), 2);
        expect(calls, [(1, 2)]);
        expect(await _rows(db, 'SELECT id, note FROM fake_v2'), [
          {'id': 1, 'note': 'step ran'},
        ]);
        final rows = await _allRows(db);
        expect(rows.remove('fake_v2'), isNotNull);
        expect(rows, before.$3, reason: 'existing rows survive the step');
      },
    );

    test(
      'a step that fails leaves the file at version 1 with nothing added',
      () async {
        final file = await installedCopy(await newCaseDir());
        final before = await _stateOf(file, version: 1);
        final failing = _NextVersionDb(fileExecutor(file), (m, from, to) async {
          // Writes DDL, a row and the version before it fails: the one
          // transaction must undo all three.
          await m.database.customStatement(
            'CREATE TABLE fake_v2 (id INTEGER PRIMARY KEY)',
          );
          await m.database.customStatement(
            'INSERT INTO fake_v2 (id) VALUES (1)',
          );
          await m.database.customStatement(
            "UPDATE sync_cursors SET value = 99 WHERE stream = 'catalog'",
          );
          await m.database.customStatement('PRAGMA user_version = 2');
          throw StateError('fake step failed');
        });
        await expectLater(
          failing.customSelect('SELECT 1').get(),
          throwsA(isA<StateError>()),
        );
        await failing.close();

        final after = await _stateOf(file, version: 1);
        expect(after.$1, 1, reason: 'the version write was rolled back');
        expect(
          after.$2,
          before.$2,
          reason: 'the table creation was rolled back',
        );
        expect(after.$3, before.$3, reason: 'the row writes were rolled back');

        // The app (version 1) still opens the untouched file.
        final app = AppDatabase(fileExecutor(file));
        expect(await _version(app), 1);
        await app.close();

        // And the upgrade can be retried: a working step now succeeds.
        final retried = _NextVersionDb(fileExecutor(file), (m, from, to) async {
          await m.database.customStatement(
            'CREATE TABLE fake_v2 (id INTEGER PRIMARY KEY)',
          );
        });
        addTearDown(retried.close);
        expect(await _version(retried), 2);
        expect(await _rows(retried, 'SELECT id FROM fake_v2'), isEmpty);
      },
    );

    test(
      'the version is committed with the steps, before drift writes it',
      () async {
        // The open fails after onUpgrade returned: drift never writes the
        // version, so only onUpgrade's own write inside its transaction can
        // record that the step ran (a re-run would fail on the existing table).
        final file = await installedCopy(await newCaseDir());
        final db = _NextVersionDb(
          fileExecutor(file),
          (m, from, to) async => m.database.customStatement(
            'CREATE TABLE fake_v2 (id INTEGER PRIMARY KEY)',
          ),
          failBeforeOpen: true,
        );
        await expectLater(
          db.customSelect('SELECT 1').get(),
          throwsA(isA<StateError>()),
        );
        await db.close();

        final after = await _stateOf(file, version: 2);
        expect(after.$1, 2);
        expect([for (final o in after.$2) o.$2], contains('fake_v2'));
      },
    );
  });

  // A first launch stopped part-way through creating the database
  // must not leave a file that never opens. The creation and its version
  // stamp are one transaction: either nothing of it stays (the file is still
  // at version 0 and the next launch creates it) or all of it does, stamped
  // version 1 (the next launch opens it).
  group('a first creation that fails part-way', () {
    Future<List<(String, String, String, String?)>> freshSchema() async {
      final fresh = testDatabase(closeAtEnd: false);
      try {
        return await _schema(fresh);
      } finally {
        await fresh.close();
      }
    }

    // The schema of an independent fresh install, made once for every case; a
    // recovered file is read anew in each.
    Future<List<(String, String, String, String?)>>? referenceSchema;

    /// The next launch opens [file] at version 1 with exactly a fresh
    /// install's schema.
    Future<void> expectNextLaunchOpens(File file) async {
      final app = AppDatabase(fileExecutor(file));
      addTearDown(app.close);
      expect(await _version(app), 1);
      _expectSameAsStored(
        await _liveObjects(app),
        _storedObjects(_readSnapshot()),
      );
      expect(await _schema(app), await (referenceSchema ??= freshSchema()));
    }

    test(
      'a statement that fails in SQLite leaves nothing of the creation',
      () async {
        final file = File('${(await newCaseDir()).path}/app.db');
        // A trigger that already has the name of one onCreate makes, so that
        // statement fails after the tables and an earlier trigger were made.
        const planted = [
          'CREATE TABLE x(a)',
          'CREATE TRIGGER catalog_attribution_insert AFTER INSERT ON x '
              'BEGIN SELECT 1; END',
        ];
        final (plantedVersion, plantedNames) = await _rawFile(file, planted);
        expect(plantedVersion, 0, reason: 'fixture sanity');
        expect(plantedNames, {
          'x',
          'catalog_attribution_insert',
        }, reason: 'fixture sanity');

        final db = AppDatabase(fileExecutor(file));
        await expectLater(
          db.customSelect('SELECT 1').get(),
          throwsA(isA<SqliteException>()),
        );
        await db.close();

        final (version, names) = await _rawFile(file);
        expect(version, 0, reason: 'the version was not stamped');
        expect(
          names,
          {'x', 'catalog_attribution_insert'},
          reason:
              'only what was there before: no trackmetadata, no trigger, '
              'no search table',
        );

        await _rawFile(file, [
          'DROP TRIGGER catalog_attribution_insert',
          'DROP TABLE x',
        ]);
        await expectNextLaunchOpens(file);
      },
    );

    for (final point in [
      'CREATE TRIGGER history_content',
      'CREATE TRIGGER catalog_attribution_update',
      'CREATE VIRTUAL TABLE IF NOT EXISTS fts_albums',
      'PRAGMA user_version',
    ]) {
      test(
        'stopped at `$point`: nothing stays and the next launch creates it',
        () async {
          final file = File('${(await newCaseDir()).path}/app.db');
          final db = _FailingCreationDb(fileExecutor(file), failOn: point);
          await expectLater(
            db.customSelect('SELECT 1').get(),
            throwsA(isA<StateError>()),
          );
          await db.close();

          final (version, names) = await _rawFile(file);
          expect(version, 0, reason: 'the version was not stamped');
          expect(names, isEmpty, reason: 'no schema object stayed');
          await expectNextLaunchOpens(file);
        },
      );
    }

    test(
      'stopped after onCreate returned: stamped version 1, and it opens',
      () async {
        // drift writes the version itself only after the open finished; the
        // stamp must already be in onCreate's own transaction.
        final file = File('${(await newCaseDir()).path}/app.db');
        final db = _FailingCreationDb(fileExecutor(file), failBeforeOpen: true);
        await expectLater(
          db.customSelect('SELECT 1').get(),
          throwsA(isA<StateError>()),
        );
        await db.close();

        expect((await _rawFile(file)).$1, 1);
        await expectNextLaunchOpens(file);
      },
    );
  });

  group('a fresh install', () {
    late AppDatabase db;
    setUp(() => db = testDatabase());

    test('is version 1', () async {
      expect(db.schemaVersion, 1);
      expect(await _version(db), 1);
    });

    test('has every table, index, trigger and search table', () async {
      final objects = await _schema(db);
      Set<String> named(String type) => {
        for (final o in objects)
          if (o.$1 == type && !o.$2.startsWith('sqlite_')) o.$2,
      };
      final tables = named('table');
      expect(
        tables.difference(_searchTables).where((t) => !t.startsWith('fts_')),
        unorderedEquals(_tables),
      );
      expect(tables, containsAll(_searchTables));
      for (final fts in _searchTables) {
        final sql = objects.singleWhere((o) => o.$2 == fts).$4!;
        expect(
          sql,
          startsWith('CREATE VIRTUAL TABLE $fts USING fts5('),
          reason: fts,
        );
      }
      expect(named('index'), unorderedEquals(schemaIndexes));
      expect({
        for (final o in objects)
          if (o.$1 == 'trigger') (o.$2, o.$3),
      }, _triggers);
      expect(named('view'), isEmpty);
    });

    test('matches the tracked version-1 schema snapshot', () async {
      _expectSameAsStored(
        await _liveObjects(db),
        _storedObjects(_readSnapshot()),
      );
    });

    test(
      'upload_runs refuses a kind, state or auto_import outside the lists',
      () async {
        Future<void> insertRun({
          String id = 'r1',
          String kind = 'folder',
          String state = 'preparing',
          int autoImport = 0,
        }) => db.customStatement(
          'INSERT INTO upload_runs (run_id, local_binding_id, kind, label, '
          'auto_import, state, created_at, updated_at) '
          "VALUES ('$id', 'bind-1', "
          "'$kind', 'Music', $autoImport, '$state', 1, 1)",
        );

        for (final kind in ['folder', 'files']) {
          await insertRun(id: 'k-$kind', kind: kind);
        }
        for (final state in [
          'preparing',
          'needs_folder',
          'sending',
          'stopped_at_limit',
          'done',
          'cancelled',
        ]) {
          await insertRun(id: 's-$state', state: state);
        }
        await insertRun(id: 'a1', autoImport: 1);
        await expectLater(
          insertRun(id: 'bad-kind', kind: 'zip'),
          throwsA(isA<SqliteException>()),
        );
        await expectLater(
          insertRun(id: 'bad-state', state: 'paused'),
          throwsA(isA<SqliteException>()),
        );
        await expectLater(
          insertRun(id: 'bad-auto', autoImport: 2),
          throwsA(isA<SqliteException>()),
        );
      },
    );

    test('upload_runs counts and root_path may be unknown (null)', () async {
      await db.customStatement(
        'INSERT INTO upload_runs (run_id, local_binding_id, kind, label, '
        'auto_import, state, created_at, updated_at) '
        "VALUES ('r1', 'bind-1', 'files', 'Two files', 0, 'preparing', 1, 1)",
      );
      final row = (await _rows(db, 'SELECT * FROM upload_runs')).single;
      for (final c in [
        'root_path',
        'files_found',
        'bytes_found',
        'files_prepared',
        'already_on_server',
        'left_out',
        'not_sent_limit',
      ]) {
        expect(row[c], isNull, reason: c);
      }
    });

    test('upload_digest_cache holds a digest per binding and path, every '
        'column required', () async {
      expect(
        [
          for (final r in await _rows(
            db,
            'SELECT name, "notnull", pk '
            "FROM pragma_table_info('upload_digest_cache') ORDER BY cid",
          ))
            (r['name'], r['notnull'], r['pk']),
        ],
        [
          ('local_binding_id', 1, 1),
          ('source_path', 1, 2),
          ('byte_length', 1, 0),
          ('mtime_ms', 1, 0),
          ('sha256', 1, 0),
          ('hashed_at', 1, 0),
        ],
      );
      Future<void> insert() => db.customStatement(
        'INSERT INTO upload_digest_cache (local_binding_id, source_path, '
        'byte_length, mtime_ms, sha256, hashed_at) '
        "VALUES ('bind-1', '/m/a.flac', 3, 1000, 'ab', 1)",
      );
      await insert();
      await expectLater(insert(), throwsA(isA<SqliteException>()));
    });

    test(
      'upload_intents has its four indexes and no last_error_message',
      () async {
        expect(await _indexColumns(db, 'idx_upload_intents_state'), [
          'local_binding_id',
          'last_state',
          'created_at',
          'batch_uuid',
          'selection_index',
          'item_uuid',
        ]);
        expect(await _indexColumns(db, 'idx_upload_intents_digest'), [
          'local_binding_id',
          'expected_sha256',
        ]);
        expect(await _indexColumns(db, 'idx_upload_intents_path'), [
          'local_binding_id',
          'source_path',
        ]);
        expect(await _indexColumns(db, 'idx_upload_intents_run'), [
          'local_binding_id',
          'run_id',
          'last_state',
          'batch_uuid',
        ]);
        final names = {
          for (final c in await _columns(db, 'upload_intents')) c.$1,
        };
        expect(names, isNot(contains('last_error_message')));
        final cleanup = {
          for (final c in await _columns(db, 'owned_file_cleanup')) c.$1,
        };
        expect(cleanup, isNot(contains('dev')));
        expect(cleanup, isNot(contains('ino')));
      },
    );

    test(
      'upload_intents has an index that serves the Uploads list order',
      () async {
        expect(await _indexColumns(db, 'idx_upload_intents_order'), [
          ...['local_binding_id', 'parent_item_uuid', 'dismissed'],
          ...['created_at', 'batch_uuid', 'selection_index', 'item_uuid'],
          ...['last_state', 'last_error_code', 'expected_sha256'],
        ]);
      },
    );

    // Between two pages of a sync the row that gives a name up can have it yet.
    test('two artists or two albums of an artist can have one name', () async {
      for (final sql in [
        "INSERT INTO artists (id, name) VALUES (1, 'Abba'), (2, 'ABBA')",
        'INSERT INTO albums (id, name, artist_id, year, is_single_grouping) '
            "VALUES (3, 'Live', 1, 1990, 0), (4, 'live', 1, 1990, 0), "
            '(5, NULL, 1, 1990, 1), (6, NULL, 1, 1990, 1), '
            '(7, NULL, 1, NULL, 1), (8, NULL, 1, NULL, 1)',
      ]) {
        await db.customStatement(sql);
      }
      expect(await _rows(db, 'SELECT id FROM artists'), hasLength(2));
      expect(await _rows(db, 'SELECT id FROM albums'), hasLength(6));
    });

    test('has the columns the upgrade tests pinned', () async {
      expect(await _columns(db, 'durable_submissions'), _submissionColumns);
      expect(await _columns(db, 'upload_intents'), _intentColumns);
      expect(await _columns(db, 'upload_runs'), _runColumns);
      expect(await _columns(db, 'owned_file_cleanup'), _cleanupColumns);

      final binding = await _notNull(db, 'server_binding');
      expect(
        binding.keys,
        containsAll([
          'instance_id',
          'local_binding_id',
          'last_base_url',
          'bound_at',
          'catalog_reconciled_at_binding',
          'user_id',
        ]),
      );
      expect((binding['instance_id'], binding['user_id']), (1, 1));
      expect(
        (await _notNull(db, 'sync_cursors')).keys,
        containsAll(['stream', 'value']),
      );

      // Unknown audio properties are NULL, never 0.
      final meta = await _notNull(db, 'trackmetadata');
      for (final col in [
        'duration',
        'bitrate_kbps',
        'sample_rate_hz',
        'channels',
      ]) {
        expect(meta[col], 0, reason: 'trackmetadata.$col is nullable');
      }
      expect((await _notNull(db, 'tracks'))['damaged_file_path'], 0);
    });

    test(
      'queue_sessions has no column for a resume point that nothing reads',
      () async {
        expect(
          [for (final c in await _columns(db, 'queue_sessions')) c.$1],
          [
            'id',
            'is_active',
            'created_at',
            'updated_at',
            'source_type',
            'source_artist_id',
            'source_album_id',
            'current_item_id',
            'current_position_ms',
            'repeat_mode',
            'shuffle_enabled',
          ],
        );
      },
    );
  });

  test('a second open of an installed file changes nothing', () async {
    final file = await installedCopy(await newCaseDir());
    final first = AppDatabase(fileExecutor(file));
    await _insertCleanup(first);
    await _insertSubmission(first, state: 'prepared');
    final schemaAfterFirst = await _schema(first);
    final rowsAfterFirst = await _allRows(first);
    await first.close();

    final second = AppDatabase(fileExecutor(file));
    addTearDown(second.close);
    expect(await _version(second), 1);
    expect(await _schema(second), schemaAfterFirst);
    expect(await _allRows(second), rowsAfterFirst);
  });

  group('a fresh install: the history store', () {
    late AppDatabase db;
    setUp(() => db = testDatabase());

    test('history_events shape, uniqueness and indexes', () async {
      final cols = {
        for (final r in await _rows(db, 'PRAGMA table_info(history_events)'))
          r['name']: (r['notnull'], r['pk']),
      };
      expect(cols, {
        'local_id': (1, 1),
        'event_uuid': (1, 0),
        'kind': (1, 0),
        'entity_type': (1, 0),
        'entity_ref': (1, 0),
        'occurred_at': (1, 0),
        'seconds_played': (0, 0),
        'track_length': (0, 0),
        'server_revision': (0, 0),
        'received_at': (0, 0),
        'pending_upload': (1, 0),
      });
      await _insertEvent(db);
      await expectLater(_insertEvent(db), throwsA(anything)); // same uuid
      await _insertEvent(db, uuid: 'e2', serverRevision: 5);
      await expectLater(
        _insertEvent(db, uuid: 'e3', serverRevision: 5),
        throwsA(anything),
      ); // same server_revision
      await _insertEvent(db, uuid: 'e4'); // many NULL server_revisions
      final indexed = <List<String>>[];
      for (final idx in await _rows(db, 'PRAGMA index_list(history_events)')) {
        final info = await _rows(db, 'PRAGMA index_xinfo("${idx['name']}")');
        indexed.add([
          for (final c in info)
            if (c['key'] == 1) '${c['name']}${c['desc'] == 1 ? ' DESC' : ''}',
        ]);
      }
      expect(
        indexed,
        containsAll([
          ['pending_upload', 'local_id'],
          ['kind', 'occurred_at DESC', 'event_uuid DESC'],
        ]),
      );
    });

    test('local_id is autoincrement (never reused after delete)', () async {
      await _insertEvent(db, uuid: 'a');
      await _insertEvent(db, uuid: 'b');
      await db.customStatement(
        "DELETE FROM history_events WHERE event_uuid = 'b'",
      );
      await _insertEvent(db, uuid: 'c');
      final ids = await _rows(
        db,
        "SELECT local_id FROM history_events WHERE event_uuid = 'c'",
      );
      expect(ids.single['local_id'], 3);
    });

    test('history_content bumps only when a payload value changes', () async {
      await _insertEvent(db);
      expect(await _counter(db), 0, reason: 'insert is not a payload update');
      Future<void> update(String set) => db.customStatement(
        "UPDATE history_events SET $set WHERE event_uuid = 'e1'",
      );
      await update('pending_upload = 0, server_revision = 9, received_at = 77');
      expect(await _counter(db), 0, reason: 'metadata is not payload');
      await update("kind = 'play'");
      expect(await _counter(db), 0, reason: 'same value: guarded');
      await update('track_length = NULL');
      expect(await _counter(db), 0, reason: 'NULL to NULL: guarded');
      var expected = 0;
      for (final set in [
        "kind = 'clicked'",
        "entity_type = 'album'",
        "entity_ref = 'x:1'",
        'occurred_at = 2000',
        'seconds_played = 13.0',
        'seconds_played = NULL',
        'track_length = 200.0',
      ]) {
        await update(set);
        expect(await _counter(db), ++expected, reason: set);
      }
    });

    test(
      'a Drift write to history_events reaches local_counters watchers',
      () async {
        await _insertEvent(db);
        final seen = StreamIterator(
          db
              .customSelect(
                "SELECT value FROM local_counters WHERE "
                "key = 'history_content'",
                readsFrom: {_table(db, 'local_counters')},
              )
              .watch()
              .map((rows) => rows.isEmpty ? 0 : rows.single.read<int>('value')),
        );
        // Registered after the database's close, so it runs before it.
        addTearDown(seen.cancel);
        // The bound only ends a wait that would otherwise never end.
        Future<int> next() async {
          expect(
            await seen.moveNext().timeout(const Duration(seconds: 10)),
            isTrue,
          );
          return seen.current;
        }

        expect(await next(), 0);
        await db.customUpdate(
          "UPDATE history_events SET kind = 'clicked' WHERE event_uuid = 'e1'",
          updates: {_table(db, 'history_events')},
          updateKind: UpdateKind.update,
        );
        expect(await next(), 1);
      },
    );

    test('at most one listen draft accumulates', () async {
      Future<void> draft(String id, String state) => db.customStatement(
        'INSERT INTO active_listens (listen_uuid, queue_session_id, '
        'queue_item_id, track_uuid, started_at, duration_seconds, '
        'accumulated_micros, last_checkpoint_at, state, final_payload_json) '
        "VALUES ('$id', 1, 1, 't', 0, NULL, 0, 0, '$state', NULL)",
      );
      await draft('l1', 'accumulating');
      await expectLater(draft('l2', 'accumulating'), throwsA(anything));
      await draft('l3', 'finalizing');
      await draft('l4', 'finalizing');
      await expectLater(draft('l5', 'paused'), throwsA(anything));
    });

    test(
      'failure and conflict-archive records exist with their keys',
      () async {
        await db.customStatement(
          'INSERT INTO history_sync_failures (event_uuid, reason, detail, '
          "failed_at) VALUES ('e1', 'conflict', 'x', 1)",
        );
        await expectLater(
          db.customStatement(
            'INSERT INTO history_sync_failures (event_uuid, reason, detail, '
            "failed_at) VALUES ('e1', 'rejected', NULL, 2)",
          ),
          throwsA(anything),
        );
        await db.customStatement(
          'INSERT INTO history_conflict_archive (event_uuid, payload_json, '
          "archived_at) VALUES ('e1', '{}', 1), ('e1', '{}', 2)",
        );
        final rows = await _rows(
          db,
          'SELECT archive_id FROM history_conflict_archive',
        );
        expect(rows.length, 2);
      },
    );
  });

  group('a fresh install: submissions, upload intents '
      'and the cleanup queue', () {
    test('durable_submissions.state accepts only the known states', () async {
      final db = testDatabase();
      for (final s in [
        'prepared',
        'sent',
        'accepted',
        'rejected',
        'ambiguous',
      ]) {
        await db.customStatement('DELETE FROM durable_submissions');
        await _insertSubmission(db, state: s);
      }
      await db.customStatement('DELETE FROM durable_submissions');
      await expectLater(
        _insertSubmission(db, state: 'done'),
        throwsA(anything),
      );
      expect(await _rows(db, 'SELECT * FROM durable_submissions'), isEmpty);
    });

    test(
      'a local reset wipes durable submissions and upload intents',
      () async {
        final db = testDatabase();
        await _insertSubmission(db, state: 'sent');
        await db.customStatement(
          'INSERT INTO upload_intents (item_uuid, batch_uuid, selection_index, '
          'display_name, last_state, local_binding_id, created_at, updated_at) '
          "VALUES ('i1', 'b1', 0, 'a.flac', 'selected', 'bind-1', 1, 1)",
        );
        await db.resetLocalData();
        expect(await _rows(db, 'SELECT * FROM durable_submissions'), isEmpty);
        expect(await _rows(db, 'SELECT * FROM upload_intents'), isEmpty);
      },
    );

    test('a local reset wipes the remembered digests', () async {
      final db = testDatabase();
      await db.customStatement(
        'INSERT INTO upload_digest_cache (local_binding_id, source_path, '
        'byte_length, mtime_ms, sha256, hashed_at) '
        "VALUES ('bind-1', '/m/a.flac', 3, 1000, 'ab', 1)",
      );
      await db.resetLocalData();
      expect(await _rows(db, 'SELECT * FROM upload_digest_cache'), isEmpty);
    });

    test('root_kind accepts only the known roots', () async {
      final db = testDatabase();
      await _insertCleanup(db);
      await expectLater(
        _insertCleanup(db, rootKind: 'documents'),
        throwsA(anything),
      );
      expect(await _rows(db, 'SELECT root_kind FROM owned_file_cleanup'), [
        {'root_kind': 'downloads'},
      ]);
    });

    test('a local reset wipes pending cleanup rows', () async {
      final db = testDatabase();
      await _insertCleanup(db);
      await _insertCleanup(db, path: '/docs/tracks/u2.m4a');
      await db.resetLocalData();
      expect(await _rows(db, 'SELECT * FROM owned_file_cleanup'), isEmpty);
    });
  });
}
