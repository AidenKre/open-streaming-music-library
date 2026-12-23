// The system can move the app's files folder (an app update on iPhone). A row
// stores a download's file name, so the moved files are still the downloads.
import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show BooleanExpressionOperators, Variable;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/just_audio_engine.dart';
import 'package:frontend/playback/local_source_policy.dart';
import 'package:frontend/playback/playback_issue_bus.dart';
import 'package:frontend/playback/playback_target_resolver.dart';
import 'package:frontend/playback/source_failure_classifier.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/queue_repository.dart';
import 'package:frontend/services/app_files_directory.dart';
import 'package:frontend/services/download/download_paths.dart';
import 'package:frontend/services/download/download_reconciliation_service.dart';
import 'package:frontend/services/download/download_status_reader.dart';
import 'package:frontend/services/download/track_downloader.dart';
import 'package:frontend/services/download_manager.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/local_cover_art_store.dart';
import 'package:frontend/services/storage/owned_file_cleanup.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:just_audio/just_audio.dart' as ja;
import 'package:mocktail/mocktail.dart';
import 'package:path/path.dart' as p;

import '../../helpers/owned_file_cleanup_rows.dart';
import '../../helpers/server_binding.dart';
import '../../helpers/test_database.dart';

/// The app as one launch sees it: the database file and the files folder.
class _Launch {
  _Launch(this.db, this.files, this.coverStore);

  final AppDatabase db;
  final Directory files;
  final LocalCoverArtStore coverStore;
  bool failDeletes = false;

  late final api = testApiClient(
    'http://test:8080',
    MockClient((_) async => http.Response.bytes([1, 2, 3], 200)),
  );
  late final cleanup = OwnedFileCleanup(
    db: db,
    documentsDirectory: () async => files,
    locks: OwnedPathLocks(),
    deleteFile: (f) =>
        failDeletes ? throw const FileSystemException('busy') : f.delete(),
  );
  late final manager = DownloadManager(
    db: db,
    coverArtStore: coverStore,
    apiClient: api,
    directoryProvider: () async => files,
    ownedFileCleanup: cleanup,
  );
  late final reconciliation = DownloadReconciliationService(
    db: db,
    statusReader: DownloadStatusReader(),
    filesFolder: () async => files,
  );

  File file(String name) => File(p.join(files.path, 'tracks', name));

  Future<Track> row(String uuid) =>
      (db.select(db.tracks)..where((t) => t.uuidId.equals(uuid))).getSingle();

  Future<void> download(String uuid) async {
    final outcome =
        await TrackDownloader(
          db: db,
          coverArtStore: coverStore,
          directoryProvider: () async => files,
          apiClient: api,
          ownedFileCleanup: cleanup,
        ).download(
          job: DownloadJob(
            uuidId: uuid,
            title: 'title',
            artist: 'artist',
            quality: 'original',
            status: const Queued(),
          ),
          generationCheck: () => true,
          onProgress: (_) {},
          registerCanceller: (_) {},
          unregisterCanceller: () {},
        );
    expect(outcome.kind, DownloadOutcomeKind.success);
  }
}

class _Plugin extends Mock implements ja.AudioPlayer {}

/// The file the engine hands the native player for the download [stored].
Future<Uri> _loadedUri(LocalSourcePolicy policy, String stored) async {
  final player = _Plugin();
  when(() => player.currentIndexStream).thenAnswer((_) => const Stream.empty());
  when(() => player.playerStateStream).thenAnswer((_) => const Stream.empty());
  when(() => player.positionStream).thenAnswer((_) => const Stream.empty());
  when(
    () => player.positionDiscontinuityStream,
  ).thenAnswer((_) => const Stream.empty());
  when(() => player.errorStream).thenAnswer((_) => const Stream.empty());
  when(() => player.playing).thenReturn(false);
  when(() => player.processingState).thenReturn(ja.ProcessingState.ready);
  when(() => player.position).thenReturn(Duration.zero);
  when(() => player.speed).thenReturn(1);
  when(() => player.currentIndex).thenReturn(0);
  when(() => player.setLoopMode(any())).thenAnswer((_) async {});
  when(player.pause).thenAnswer((_) async {});
  when(player.dispose).thenAnswer((_) async {});
  when(
    () => player.setAudioSources(
      any(),
      initialIndex: any(named: 'initialIndex'),
      initialPosition: any(named: 'initialPosition'),
    ),
  ).thenAnswer((_) async => null);
  final engine = JustAudioEngine(player, localSources: policy);
  addTearDown(engine.dispose);
  await engine.setSeed([
    QueuePlaybackEntry(
      itemId: 1,
      queueType: 'main',
      canonicalPosition: 0,
      playPosition: 0,
      uuidId: 'good',
      filePath: stored,
    ),
  ], currentItemId: 1);
  final sources = verify(
    () => player.setAudioSources(
      captureAny(),
      initialIndex: any(named: 'initialIndex'),
      initialPosition: any(named: 'initialPosition'),
    ),
  ).captured.single;
  return ((sources as List<ja.AudioSource>).single as ja.UriAudioSource).uri;
}

late Directory _temp;

File get _dbFile => File(p.join(_temp.path, 'database.db'));

Future<_Launch> _launch(String folder) async {
  final db = AppDatabase(NativeDatabase(_dbFile));
  addTearDown(db.close);
  final files = Directory(p.join(_temp.path, folder));
  final coverStore = await LocalCoverArtStore.create(
    directoryProvider: () async => files,
    apiClient: testApiClient(
      'http://test:8080',
      MockClient((_) async => http.Response('', 404)),
    ),
  );
  return _Launch(db, files, coverStore);
}

Future<void> _insertTracks(AppDatabase db, List<String> uuids) async {
  for (final uuid in uuids) {
    await db
        .into(db.tracks)
        .insert(
          TracksCompanion.insert(
            uuidId: uuid,
            createdAt: 0,
            lastUpdated: 0,
            revision: 1,
          ),
        );
    await db
        .into(db.trackmetadata)
        .insert(TrackmetadataCompanion.insert(uuidId: uuid));
  }
}

/// Rewrites every stored name to the full path an older install held.
Future<void> _storeFullPaths(_Launch app) async {
  final folder = '${p.join(app.files.path, 'tracks')}${p.separator}';
  for (final (table, column) in const [
    ('tracks', 'file_path'),
    ('tracks', 'damaged_file_path'),
    ('owned_file_cleanup', 'path'),
  ]) {
    await app.db.customStatement(
      'UPDATE $table SET $column = ? || $column WHERE $column IS NOT NULL',
      [folder],
    );
  }
}

/// One download that plays (`good`), one marked damaged (`bad`) and one
/// deleted while its file could not be removed (`gone`), then the files folder
/// moves and the same database is opened again.
Future<_Launch> _downloadThenMove({required bool fullPaths}) async {
  final before = await _launch('before');
  await seedTestBinding(before.db);
  await _insertTracks(before.db, ['good', 'bad', 'gone']);
  for (final uuid in ['good', 'bad', 'gone']) {
    await before.download(uuid);
  }
  expect(
    await before.reconciliation.markDamaged(
      'bad',
      (await before.row('bad')).filePath!,
    ),
    isTrue,
  );
  before.failDeletes = true;
  await before.manager.deleteDownload('gone');
  expect(await pendingOwnedFileCleanups(before.db), 1);
  if (fullPaths) await _storeFullPaths(before);
  before.manager.dispose();
  await before.db.close();
  before.files.renameSync(p.join(_temp.path, 'after'));
  return _launch('after');
}

Future<void> _expectStillDownloaded(_Launch app) async {
  final rows = [await app.row('good'), await app.row('bad')];
  expect(await app.reconciliation.reconcile(), isFalse);
  expect(await app.reconciliation.reconcileTrack('good'), isFalse);
  expect([await app.row('good'), await app.row('bad')], rows);
  expect(rows[1].damagedFilePath, rows[1].filePath);
  expect((await app.db.watchDownloadedStats().first).count, 1);

  final track = await app.db.getTrackByUuid('good');
  await app.manager.enqueueTracks([
    TrackUI.fromQueryRow(track.single),
  ], quality: 'original');
  expect(app.manager.state.jobs, isEmpty);
}

Future<void> _expectPlaysTheMovedFile(_Launch app) async {
  final container = ProviderContainer(
    overrides: [
      databaseProvider.overrideWithValue(app.db),
      filesDirectoryProvider.overrideWithValue(app.files),
    ],
  );
  addTearDown(container.dispose);
  expect(await container.read(downloadDirectoryProvider)(), app.files);

  final stored = (await app.row('good')).filePath!;
  final policy = container.read(localSourcePolicyProvider);
  expect(await _loadedUri(policy, stored), app.file('good.audio').uri);
  final resolver = PlaybackTargetResolver(
    QueueRepository(app.db),
    localSources: policy,
  );
  final offline = await resolver.filterPlayableOffline(['good']);
  expect(offline.playable, ['good']);
  expect(offline.issues, isEmpty);
  final kind = await container
      .read(sourceFailureClassifierProvider)
      .classify(trackUuid: 'good', filePath: stored, uncertain: false);
  expect(kind, SourceFailureKind.damagedLocalFile, reason: 'present');
}

Future<void> _expectDeletesStillWork(_Launch app) async {
  expect(app.file('gone.audio').existsSync(), isTrue);
  await app.cleanup.runPass({'test'});
  expect(app.file('gone.audio').existsSync(), isFalse);

  await app.manager.deleteDownloadsForUuids(['good', 'bad']);
  expect(app.file('good.audio').existsSync(), isFalse);
  expect(app.file('bad.audio').existsSync(), isFalse);
  expect(await pendingOwnedFileCleanups(app.db), 0);
}

void _movedFolder() {
  for (final fullPaths in [false, true]) {
    final rows = fullPaths ? 'old full paths' : 'file names';
    test('after the move, rows with $rows are still downloaded, play the '
        'moved file and can be deleted', () async {
      final app = await _downloadThenMove(fullPaths: fullPaths);
      await _expectStillDownloaded(app);
      await _expectPlaysTheMovedFile(app);
      await _expectDeletesStillWork(app);
      app.manager.dispose();
    });
  }

  test(
    'a re-download of an old full-path row removes the moved file',
    () async {
      final app = await _downloadThenMove(fullPaths: true);
      await app.download('bad');
      expect((await app.row('bad')).filePath, 'bad.audio');
      expect((await app.row('bad')).damagedFilePath, isNull);
      expect(app.file('bad.audio').existsSync(), isTrue);
      expect(
        await pendingOwnedFileCleanups(app.db),
        1,
        reason: 'only the delete that was already waiting',
      );
    },
  );

  test('a file that is gone after the move is still cleared', () async {
    final app = await _downloadThenMove(fullPaths: true);
    app.file('good.audio').deleteSync();
    expect(await app.reconciliation.reconcile(), isTrue);
    expect((await app.row('good')).filePath, isNull);
    expect((await app.row('bad')).filePath, isNotNull);
  });
}

void _storedValues() {
  test('a new download stores the file name, never a full path', () async {
    final app = await _launch('files');
    await _insertTracks(app.db, ['u1']);
    await app.download('u1');
    expect((await app.row('u1')).filePath, 'u1.audio');
    expect(app.file('u1.audio').existsSync(), isTrue);
  });

  test('an old full path reads as its file name; other paths are kept', () {
    final old = p.join(p.separator, 'old', 'tracks', 'u1.m4a');
    expect(storedDownload(old), 'u1.m4a');
    expect(storedDownload('u1.m4a'), 'u1.m4a');
    for (final other in [
      p.join(p.separator, 'old', 'notes.m4a'),
      p.join('tracks', 'u1.m4a'),
    ]) {
      expect(storedDownload(other), other);
    }
  });
}

/// Queues the clean-up of [queued] while a track still stores [held] in
/// [column], and returns what the attempt did with the file `u1.m4a`.
Future<(OwnedCleanupOutcome, bool)> _cleanWhileHeld({
  required String queued,
  required String held,
  String column = 'file_path',
}) async {
  final app = await _launch('files');
  final token = await seedTestBinding(app.db);
  await _insertTracks(app.db, ['u1']);
  Directory(p.join(app.files.path, 'tracks')).createSync(recursive: true);
  final file = app.file('u1.m4a')..writeAsBytesSync([1]);
  await app.db.customStatement('UPDATE tracks SET $column = ?', [held]);
  final ids = await app.db.transaction(
    () => app.cleanup.enqueueInTransaction([queued], localBindingId: token),
  );
  final outcomes = await app.cleanup.cleanRows(ids, bindingToken: token);
  return (outcomes[ids.single]!, file.existsSync());
}

void _stillInUse() {
  final old = p.join(p.separator, 'old', 'tracks', 'u1.m4a');
  final forms = {
    'a name, held as a name': ('u1.m4a', 'u1.m4a'),
    'a name, held as an old full path': ('u1.m4a', old),
    'an old full path, held as a name': (old, 'u1.m4a'),
    'a name, held as a Windows path': ('u1.m4a', r'C:\Docs\tracks\u1.m4a'),
  };
  for (final column in ['file_path', 'damaged_file_path']) {
    for (final MapEntry(key: form, value: (queued, held)) in forms.entries) {
      test('keeps a file still in $column: queued as $form', () async {
        expect(
          await _cleanWhileHeld(queued: queued, held: held, column: column),
          (OwnedCleanupOutcome.retired, true),
        );
      });
    }
  }

  test('a row holding another name does not keep the file', () async {
    for (final held in ['xu1.m4a', p.join(p.separator, 'tracks', 'u1.m4')]) {
      expect(await _cleanWhileHeld(queued: 'u1.m4a', held: held), (
        OwnedCleanupOutcome.deleted,
        false,
      ));
      _dbFile.deleteSync();
    }
  });

  test('a full path and its name take one lock', () async {
    final locks = OwnedPathLocks();
    final release = Completer<void>();
    final order = <String>[];
    final first = locks.withLock(old, () async {
      await release.future;
      order.add('full path');
    });
    final second = locks.withLock('u1.m4a', () async => order.add('name'));
    await pumpEventQueue();
    expect(order, isEmpty);
    release.complete();
    await Future.wait([first, second]);
    expect(order, ['full path', 'name']);
  });

  test('the in-use check is served by the index of each path column', () async {
    final db = testDatabase();
    final query = db.select(db.tracks)
      ..where(
        (t) =>
            namesDownload(t.filePath, 'u1.m4a') |
            namesDownload(t.damagedFilePath, 'u1.m4a'),
      );
    final built = query.constructQuery();
    final plan = await db
        .customSelect(
          'EXPLAIN QUERY PLAN ${built.sql}',
          variables: [
            for (final v in built.boundVariables) Variable<Object>(v),
          ],
        )
        .get();
    final text = plan.map((r) => r.read<String>('detail')).join('\n');
    expect(text, contains('idx_tracks_file_path'));
    expect(text, contains('idx_tracks_damaged_file_path'));
    expect(text, isNot(contains('SCAN tracks')));
  });
}

void main() {
  setUpAll(() {
    registerFallbackValue(<ja.AudioSource>[]);
    registerFallbackValue(ja.LoopMode.off);
  });

  setUp(() {
    _temp = Directory.systemTemp.createTempSync('moved_folder_test_');
  });

  tearDown(() => _temp.deleteSync(recursive: true));

  group('a moved files folder', _movedFolder);
  group('stored values', _storedValues);
  group('the clean-up in-use check', _stillInUse);
}
