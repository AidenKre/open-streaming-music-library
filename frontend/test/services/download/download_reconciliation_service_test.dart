import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value, Variable;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/services/download/download_reconciliation_service.dart';
import 'package:frontend/services/download/download_status_reader.dart';
import 'package:frontend/services/storage/owned_file_cleanup.dart';
import 'package:path/path.dart' as p;

import '../../helpers/test_database.dart';

Future<void> _insertTrack(
  AppDatabase db,
  String uuid, {
  String? filePath,
  int? downloadedBitrateKbps,
  int? fileSizeBytes,
  String? downloadedQuality,
}) async {
  await db
      .into(db.tracks)
      .insert(
        TracksCompanion.insert(
          uuidId: uuid,
          createdAt: 0,
          lastUpdated: 0,
          revision: 1,
          filePath: Value(filePath),
          downloadedBitrateKbps: Value(downloadedBitrateKbps),
          fileSizeBytes: Value(fileSizeBytes),
          downloadedQuality: Value(downloadedQuality),
        ),
      );
}

Future<String?> _damagedPath(AppDatabase db, String uuid) async =>
    (await (db.select(
      db.tracks,
    )..where((t) => t.uuidId.equals(uuid))).getSingle()).damagedFilePath;

Future<({String? filePath, int? bitrate, int? size, String? quality})>
_readDownloadState(AppDatabase db, String uuid) async {
  final row = await (db.select(
    db.tracks,
  )..where((t) => t.uuidId.equals(uuid))).getSingle();
  return (
    filePath: row.filePath,
    bitrate: row.downloadedBitrateKbps,
    size: row.fileSizeBytes,
    quality: row.downloadedQuality,
  );
}

/// Whether [uuid]'s row counts as a usable download (the predicate every
/// "Downloaded" status reads), read directly from the row.
Future<bool> _usable(AppDatabase db, String uuid) async {
  final rows = await db
      .customSelect(
        'SELECT t.uuid_id FROM tracks AS t '
        'WHERE t.uuid_id = ? AND $usableDownloadPredicate',
        variables: [Variable.withString(uuid)],
      )
      .get();
  return rows.isNotEmpty;
}

/// The real path locks; [requested], when armed, completes once the next
/// holder's call has been handed to them (it is then waiting its turn).
class _ObservedLocks extends OwnedPathLocks {
  Completer<void>? requested;

  @override
  Future<T> withLock<T>(String path, Future<T> Function() body) {
    final queued = super.withLock(path, body);
    final signal = requested;
    requested = null;
    signal?.complete();
    return queued;
  }
}

void main() {
  late AppDatabase db;
  late DownloadStatusReader reader;
  late DownloadReconciliationService service;
  late Directory tmp;

  setUp(() async {
    db = testDatabase(closeAtEnd: false);
    reader = DownloadStatusReader();
    tmp = await Directory.systemTemp.createTemp('reconcile_test_');
    service = DownloadReconciliationService(
      db: db,
      statusReader: reader,
      filesFolder: () async => tmp,
    );
  });

  tearDown(() async {
    reader.dispose();
    await db.close();
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  test('clears DB fields for tracks whose file is missing', () async {
    await _insertTrack(
      db,
      'a',
      filePath: p.join(tmp.path, 'never-existed.m4a'),
      downloadedBitrateKbps: 320,
      fileSizeBytes: 12345,
      downloadedQuality: '320',
    );

    final changed = await service.reconcile();

    expect(changed, isTrue);
    final state = await _readDownloadState(db, 'a');
    expect(state.filePath, isNull);
    expect(state.bitrate, isNull);
    expect(state.size, isNull);
    expect(state.quality, isNull);
  });

  test('reconciles one track on request (5B.0d playback recovery)', () async {
    await _insertTrack(
      db,
      'a',
      filePath: p.join(tmp.path, 'missing-a.m4a'),
      downloadedBitrateKbps: 320,
      fileSizeBytes: 1,
      downloadedQuality: '320',
    );
    final kept = File(p.join(tmp.path, 'b.m4a'))..writeAsStringSync('x');
    await _insertTrack(
      db,
      'b',
      filePath: kept.path,
      downloadedBitrateKbps: 320,
      fileSizeBytes: 1,
      downloadedQuality: '320',
    );
    expect(await service.reconcileTrack('b'), isFalse);
    expect(await service.reconcileTrack('a'), isTrue);
    expect((await _readDownloadState(db, 'a')).filePath, isNull);
    expect((await _readDownloadState(db, 'b')).filePath, kept.path);
  });

  // A download that exists but failed to play.
  group('markDamaged', () {
    test('marks the path damaged and keeps the download and its details '
        '(2026-11-09: the re-download knows the original quality)', () async {
      await _insertTrack(
        db,
        'a',
        filePath: '/dl/a.m4a',
        downloadedBitrateKbps: 320,
        fileSizeBytes: 9,
        downloadedQuality: '320',
      );
      final before = reader.downloadStatusVersion.value;
      expect(await service.markDamaged('a', '/dl/a.m4a'), isTrue);
      final state = await _readDownloadState(db, 'a');
      expect(state, (
        filePath: '/dl/a.m4a',
        bitrate: 320,
        size: 9,
        quality: '320',
      ));
      expect(await _damagedPath(db, 'a'), '/dl/a.m4a');
      expect(reader.downloadStatusVersion.value, before + 1);
      // A second mark of the same file changes nothing.
      expect(await service.markDamaged('a', '/dl/a.m4a'), isFalse);
      expect(reader.downloadStatusVersion.value, before + 1);
    });

    test(
      'a damaged download is not a usable one: no Downloaded status',
      () async {
        final file = File(p.join(tmp.path, 'a.m4a'))..writeAsStringSync('x');
        await _insertTrack(db, 'a', filePath: file.path);
        expect(await _usable(db, 'a'), isTrue);
        await service.markDamaged('a', file.path);
        expect(await _usable(db, 'a'), isFalse);
      },
    );

    test(
      'the full reconcile clears a damaged download whose file is gone',
      () async {
        await _insertTrack(
          db,
          'a',
          filePath: p.join(tmp.path, 'gone.m4a'),
          downloadedQuality: '320',
        );
        await service.markDamaged('a', p.join(tmp.path, 'gone.m4a'));
        expect(await service.reconcile(), isTrue);
        expect((await _readDownloadState(db, 'a')).filePath, isNull);
        expect(await _damagedPath(db, 'a'), isNull);
      },
    );

    test('a path that changed meanwhile (a new download) wins', () async {
      await _insertTrack(db, 'a', filePath: '/dl/new-a.m4a');
      expect(await service.markDamaged('a', '/dl/old-a.m4a'), isFalse);
      expect((await _readDownloadState(db, 'a')).filePath, '/dl/new-a.m4a');
      expect(await _damagedPath(db, 'a'), isNull);
    });

    test('the full reconcile forgets a damaged download whose file is gone, '
        'keeps one that is still there', () async {
      final gone = p.join(tmp.path, 'gone.m4a');
      final kept = File(p.join(tmp.path, 'kept.m4a'));
      await kept.writeAsString('bad audio');
      await _insertTrack(db, 'a', filePath: gone);
      await _insertTrack(db, 'b', filePath: kept.path);
      expect(await service.markDamaged('a', gone), isTrue);
      expect(await service.markDamaged('b', kept.path), isTrue);
      expect(await service.reconcile(), isTrue);
      expect(await _damagedPath(db, 'a'), isNull);
      expect((await _readDownloadState(db, 'a')).filePath, isNull);
      expect(await _damagedPath(db, 'b'), kept.path);
      expect((await _readDownloadState(db, 'b')).filePath, kept.path);
    });
  });

  test('a one-track reconcile keeps a path that changed meanwhile', () async {
    await _insertTrack(
      db,
      'a',
      filePath: p.join(tmp.path, 'old-a.m4a'),
      downloadedBitrateKbps: 320,
      fileSizeBytes: 1,
      downloadedQuality: '320',
    );
    final fresh = p.join(tmp.path, 'new-a.m4a');
    final racing = DownloadReconciliationService(
      filesFolder: () async => tmp,
      db: db,
      statusReader: reader,
      fileExists: (path) async {
        // A re-download commits a new path while the old one is checked.
        await (db.update(db.tracks)..where((t) => t.uuidId.equals('a'))).write(
          TracksCompanion(filePath: Value(fresh)),
        );
        return false;
      },
    );
    await racing.reconcileTrack('a');
    expect((await _readDownloadState(db, 'a')).filePath, fresh);
  });

  test('leaves tracks with on-disk files untouched', () async {
    final f = File(p.join(tmp.path, 'present.m4a'));
    await f.writeAsString('audio');
    await _insertTrack(
      db,
      'a',
      filePath: f.path,
      downloadedBitrateKbps: 256,
      fileSizeBytes: 999,
      downloadedQuality: '256',
    );

    final changed = await service.reconcile();

    expect(changed, isFalse);
    final state = await _readDownloadState(db, 'a');
    expect(state.filePath, f.path);
    expect(state.bitrate, 256);
    expect(state.size, 999);
    expect(state.quality, '256');
  });

  test('mixed: clears only the rows whose files vanished', () async {
    final keep = File(p.join(tmp.path, 'keep.m4a'));
    await keep.writeAsString('audio');
    await _insertTrack(
      db,
      'keep',
      filePath: keep.path,
      downloadedBitrateKbps: 320,
      downloadedQuality: '320',
    );
    await _insertTrack(
      db,
      'gone',
      filePath: p.join(tmp.path, 'gone.m4a'),
      downloadedBitrateKbps: 192,
      downloadedQuality: '192',
    );
    // Tracks with no file_path at all are skipped entirely.
    await _insertTrack(db, 'never');

    final changed = await service.reconcile();

    expect(changed, isTrue);
    expect((await _readDownloadState(db, 'keep')).filePath, keep.path);
    expect((await _readDownloadState(db, 'gone')).filePath, isNull);
    expect((await _readDownloadState(db, 'never')).filePath, isNull);
  });

  test('bumps downloadStatusVersion when rows are cleared', () async {
    await _insertTrack(db, 'a', filePath: p.join(tmp.path, 'gone.m4a'));
    final before = reader.downloadStatusVersion.value;

    await service.reconcile();

    expect(reader.downloadStatusVersion.value, before + 1);
  });

  test('does not bump downloadStatusVersion when nothing changes', () async {
    final f = File(p.join(tmp.path, 'present.m4a'));
    await f.writeAsString('audio');
    await _insertTrack(db, 'a', filePath: f.path);
    final before = reader.downloadStatusVersion.value;

    await service.reconcile();

    expect(reader.downloadStatusVersion.value, before);
  });

  test(
    'cleared track no longer appears in file_path IS NOT NULL query',
    () async {
      await _insertTrack(db, 'gone', filePath: p.join(tmp.path, 'gone.m4a'));

      await service.reconcile();

      final rows = await db
          .customSelect(
            'SELECT uuid_id FROM tracks WHERE file_path IS NOT NULL',
          )
          .get();
      expect(rows, isEmpty);
    },
  );

  test('concurrent reconcile calls dedupe onto a single run', () async {
    final checks = <String, int>{};
    final gate = Completer<void>();
    final held = Completer<void>();
    final svc = DownloadReconciliationService(
      filesFolder: () async => tmp,
      db: db,
      statusReader: reader,
      fileExists: (path) async {
        checks[path] = (checks[path] ?? 0) + 1;
        if (!held.isCompleted) held.complete();
        await gate.future;
        return false;
      },
    );
    await _insertTrack(db, 'a', filePath: p.join(tmp.path, 'a.m4a'));
    await _insertTrack(db, 'b', filePath: p.join(tmp.path, 'b.m4a'));

    // Both calls start while the first run is still parked on the gate, so
    // the second one can only dedupe onto it.
    final first = svc.reconcile();
    await held.future; // the first run is parked on its first check
    final second = svc.reconcile();
    gate.complete();
    final results = await Future.wait([first, second]);

    // Both callers get the one run's answer (a second run would find the
    // rows already cleared and answer false).
    expect(results, [true, true]);
    // One run: each path is scanned once and re-checked once under its path
    // lock; a second concurrent scan would add more checks.
    expect(checks.values, everyElement(2));
    expect(checks, hasLength(2));
  });
  // Reconcile drops a download's reference only for the path it found
  // missing, re-checked under the app-wide path lock the downloader holds
  // from its rename to its DB write.
  group('8B.2b: reconcile vs a download committing meanwhile', () {
    test(
      'a full reconcile keeps a new path committed during the scan',
      () async {
        final old = p.join(tmp.path, 'old-a.m4a');
        await _insertTrack(db, 'a', filePath: old, downloadedQuality: '320');
        final fresh = p.join(tmp.path, 'new-a.m4a');
        final racing = DownloadReconciliationService(
          filesFolder: () async => tmp,
          db: db,
          statusReader: reader,
          locks: OwnedPathLocks(),
          fileExists: (path) async {
            if (path == old) {
              // A re-download commits a new path while the old one is checked.
              await (db.update(db.tracks)..where((t) => t.uuidId.equals('a')))
                  .write(TracksCompanion(filePath: Value(fresh)));
              return false;
            }
            return true;
          },
        );
        await racing.reconcile();
        expect((await _readDownloadState(db, 'a')).filePath, fresh);
        expect((await _readDownloadState(db, 'a')).quality, '320');
      },
    );

    for (final oneTrack in [false, true]) {
      test(
        '${oneTrack ? 'a one-track' : 'a full'} reconcile waits for a '
        'download holding the same path and keeps what it committed',
        () async {
          final path = p.join(tmp.path, 'a.m4a'); // missing at the scan
          await _insertTrack(db, 'a', filePath: path, downloadedQuality: '128');
          final locks = _ObservedLocks();
          final scanned = Completer<void>();
          final svc = DownloadReconciliationService(
            filesFolder: () async => tmp,
            db: db,
            statusReader: reader,
            locks: locks,
            fileExists: (path) async {
              final exists = File(path).existsSync();
              if (!scanned.isCompleted) scanned.complete(); // the scan's check
              return exists;
            },
          );
          // The downloader's commit window on the same path: rename, then the
          // DB write, under the path lock.
          final release = Completer<void>();
          final commit = locks.withLock(path, () async {
            await release.future;
            await File(path).writeAsBytes([1, 2, 3]);
            await (db.update(db.tracks)..where((t) => t.uuidId.equals('a')))
                .write(const TracksCompanion(downloadedQuality: Value('320')));
          });
          final asked = Completer<void>();
          locks.requested = asked;
          final run = oneTrack ? svc.reconcileTrack('a') : svc.reconcile();
          try {
            await scanned.future; // found missing before the download landed
            await asked.future; // the reconcile waits for the commit's lock
          } finally {
            release.complete();
          }
          await commit;
          await run;
          final state = await _readDownloadState(db, 'a');
          expect(
            (state.filePath, state.quality),
            (path, '320'),
            reason: 'the committed download is still referenced',
          );
        },
      );
    }

    test('a missing file is still cleared under the lock', () async {
      final path = p.join(tmp.path, 'gone.m4a');
      await _insertTrack(db, 'a', filePath: path, downloadedQuality: '320');
      final svc = DownloadReconciliationService(
        filesFolder: () async => tmp,
        db: db,
        statusReader: reader,
        locks: OwnedPathLocks(),
      );
      expect(await svc.reconcile(), isTrue);
      expect((await _readDownloadState(db, 'a')).filePath, isNull);
    });
  });
  // Rows are cleared one by one; a failure on a later row must not hide
  // the rows already cleared from the download status.
  test('8B.2b review: a failure after a row was cleared still publishes '
      'the change', () async {
    final a = p.join(tmp.path, 'a.m4a');
    final b = p.join(tmp.path, 'b.m4a');
    await _insertTrack(db, 'a', filePath: a);
    await _insertTrack(db, 'b', filePath: b);
    final seen = <String, int>{};
    final svc = DownloadReconciliationService(
      filesFolder: () async => tmp,
      db: db,
      statusReader: reader,
      locks: OwnedPathLocks(),
      fileExists: (path) async {
        final n = seen[path] = (seen[path] ?? 0) + 1;
        if (path == b && n == 2) throw const FileSystemException('EIO');
        return false;
      },
    );
    final before = reader.downloadStatusVersion.value;
    await expectLater(svc.reconcile(), throwsA(isA<FileSystemException>()));
    expect((await _readDownloadState(db, 'a')).filePath, isNull);
    expect(reader.downloadStatusVersion.value, before + 1);
  });
}
