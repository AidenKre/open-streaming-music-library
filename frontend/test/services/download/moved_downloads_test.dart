import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/main.dart';
import 'package:frontend/playback/local_source_policy.dart';
import 'package:frontend/repositories/queue_repository.dart';
import 'package:frontend/services/download/download_reconciliation_service.dart';
import 'package:frontend/services/download/download_status_reader.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/storage/owned_file_cleanup.dart';
import 'package:path/path.dart' as p;

import '../../helpers/library_seed.dart';
import '../../helpers/owned_file_cleanup_rows.dart';
import '../../helpers/server_binding.dart';
import '../../helpers/test_container.dart';
import '../../helpers/test_database.dart';

late AppDatabase _db;
late Directory _root;

/// The app's folder before and after the system moved it.
Directory get _old => Directory(p.join(_root.path, 'old'));
Directory get _new => Directory(p.join(_root.path, 'new'));

String _in(Directory appFiles, String name) =>
    p.join(appFiles.path, 'tracks', name);

Future<void> _write(String path) async {
  await File(path).parent.create(recursive: true);
  await File(path).writeAsBytes([1, 2, 3]);
}

Future<void> _record(String uuid, String path, {bool isDamaged = false}) =>
    (_db.update(_db.tracks)..where((t) => t.uuidId.equals(uuid))).write(
      TracksCompanion(
        filePath: Value(path),
        damagedFilePath: Value(isDamaged ? path : null),
      ),
    );

Future<Map<String, (String?, String?)>> _storedPaths() async => {
  for (final row in await _db.select(_db.tracks).get())
    row.uuidId: (row.filePath, row.damagedFilePath),
};

Future<void> _start() => findMovedDownloads(_db, () async => _new);

Future<bool> _forgetLostFiles() {
  final reader = DownloadStatusReader();
  addTearDown(reader.dispose);
  return DownloadReconciliationService(
    db: _db,
    statusReader: reader,
  ).reconcile();
}

void main() {
  setUp(() async {
    _db = testDatabase();
    _root = await Directory.systemTemp.createTemp('moved_downloads_test_');
    await seedLibrary(_db, [
      for (final uuid in ['a', 'b'])
        placedTrack(uuid, (1, 'Artist'), (1, 'Album')),
    ]);
  });
  tearDown(() => _root.delete(recursive: true));

  _downloadTests();
  _cleanupTests();
  _startTests();
  _failedLookTests();
}

void _downloadTests() {
  group('the downloads of an app whose folder has moved', () {
    test('play from the new folder and none is forgotten', () async {
      await _write(_in(_old, 'a.m4a'));
      await _write(_in(_old, 'b.new-7.flac'));
      await _record('a', _in(_old, 'a.m4a'));
      await _record('b', _in(_old, 'b.new-7.flac'));
      await _old.rename(_new.path);

      await _start();

      expect(await _forgetLostFiles(), isFalse);
      await seedTestBinding(_db);
      final queue = QueueRepository(_db);
      final session = await queue.createSessionFromExplicitList(
        sourceType: 'explicit',
        trackUuids: ['a', 'b'],
      );
      final policy = LocalSourcePolicy();
      expect(
        [
          for (final entry in await queue.getPlaybackEntries(session))
            policy.localPathFor(entry),
        ],
        [_in(_new, 'a.m4a'), _in(_new, 'b.new-7.flac')],
      );
    });

    test('keep the mark of a damaged one on the file it is about', () async {
      await _write(_in(_new, 'a.m4a'));
      await _record('a', _in(_old, 'a.m4a'), isDamaged: true);

      await _start();

      final path = _in(_new, 'a.m4a');
      expect((await _storedPaths())['a'], (path, path));
    });

    test('are left at their path where the file is there or in neither '
        'folder', () async {
      await _write(_in(_old, 'a.m4a'));
      await _write(_in(_new, 'a.m4a'));
      await _record('a', _in(_old, 'a.m4a'));
      await _record('b', _in(_old, 'b.m4a'));

      await _start();

      expect(await _storedPaths(), {
        'a': (_in(_old, 'a.m4a'), null),
        'b': (_in(_old, 'b.m4a'), null),
      });
      expect(await _forgetLostFiles(), isTrue);
      expect(await _storedPaths(), {
        'a': (_in(_old, 'a.m4a'), null),
        'b': (null, null),
      });
    });
  });
}

void _cleanupTests() {
  test('a file that still has to be cleaned up is deleted from the new folder, '
      'and a second start writes nothing', () async {
    await _write(_in(_old, 'a.m4a'));
    const dropped = ['c.m4a', 'd.m4a'];
    for (final name in dropped) {
      await _write(_in(_old, name));
    }
    await _record('a', _in(_old, 'a.m4a'));
    final cleanup = OwnedFileCleanup(
      db: _db,
      documentsDirectory: () async => _new,
      locks: OwnedPathLocks(),
    );
    final ids = await cleanup.enqueueInTransaction([
      for (final name in dropped) _in(_old, name),
    ], localBindingId: null);
    await _old.rename(_new.path);

    await _start();
    final written = await _db.rowsWritten();
    await _start();

    expect(await _db.rowsWritten(), written);
    expect((await _storedPaths())['a'], (_in(_new, 'a.m4a'), null));
    expect(await ownedFileCleanupRows(_db, ['path']), [
      for (final name in dropped) {'path': _in(_new, name)},
    ]);
    expect(await cleanup.cleanRows(ids, bindingToken: null), {
      for (final id in ids) id: OwnedCleanupOutcome.deleted,
    });
    expect(
      [
        for (final file in File(_in(_new, 'a.m4a')).parent.listSync())
          file.path,
      ],
      [_in(_new, 'a.m4a')],
    );
  });
}

void _startTests() {
  test('a database of another version does not stop the start', () async {
    final file = File(p.join(_root.path, 'database.db'));
    final later = AppDatabase(fileExecutor(file));
    await later.customStatement('PRAGMA user_version = 2');
    await later.close();
    final refused = AppDatabase(fileExecutor(file));
    addTearDown(refused.close);

    await expectLater(findMovedDownloads(refused, () async => _new), completes);
  });
}

/// The check for lost files as the app wires it, in the moved folder.
DownloadReconciliationService _appCheck() => testContainer(
  db: _db,
  offline: true,
  overrides: [
    coverArtDirectoryProvider.overrideWithValue(Directory('/covers')),
    downloadDirectoryProvider.overrideWithValue(() async => _new),
  ],
).read(downloadReconciliationServiceProvider);

/// Refuses the new path of track b, as a full disk may. Clearing a row still
/// works.
Future<void> _refuseNewPathOfB() => _db.customStatement(
  'CREATE TRIGGER no_room BEFORE UPDATE ON tracks '
  "WHEN NEW.uuid_id = 'b' AND NEW.file_path IS NOT NULL "
  "BEGIN SELECT RAISE(ABORT, 'database or disk is full'); END",
);

void _failedLookTests() {
  group('a new path that cannot be stored', () {
    late Map<String, (String?, String?)> before;

    setUp(() async {
      for (final uuid in ['a', 'b']) {
        await _write(_in(_old, '$uuid.m4a'));
        await _record(uuid, _in(_old, '$uuid.m4a'));
      }
      await _old.rename(_new.path);
      await _refuseNewPathOfB();
      before = await _storedPaths();
    });

    test('ends the check with every download kept, and the next check finds '
        'them', () async {
      await _start();
      final check = _appCheck();

      await expectLater(check.reconcile(), throwsA(anything));
      expect(await _storedPaths(), before);

      await _db.customStatement('DROP TRIGGER no_room');
      expect(await check.reconcile(), isFalse);
      expect(await _storedPaths(), {
        for (final uuid in ['a', 'b']) uuid: (_in(_new, '$uuid.m4a'), null),
      });
    });

    test('keeps the download whose file playback did not find', () async {
      await expectLater(_appCheck().reconcileTrack('a'), throwsA(anything));

      expect(await _storedPaths(), before);
    });
  });
}
