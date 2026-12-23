import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/repositories/queue_repository.dart';
import 'package:frontend/services/download/track_downloader.dart';
import 'package:frontend/services/download_manager.dart';
import 'package:frontend/services/local_cover_art_store.dart';
import 'package:frontend/services/quality_presets.dart';
import 'package:frontend/services/queue_warm_service.dart';
import 'package:frontend/services/storage/owned_file_cleanup.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

import '../helpers/no_server_api.dart';
import '../helpers/run_async_until.dart';
import '../helpers/spy_inner_client.dart';
import '../helpers/test_database.dart';

TrackUI _track(
  String uuid, {
  String? title,
  String? artist,
  int? coverArtId,
  String? filePath,
  int? downloadedBitrateKbps,
  String? downloadedQuality,
}) {
  return TrackUI(
    uuidId: uuid,
    createdAt: 0,
    lastUpdated: 0,
    title: title ?? 'Title $uuid',
    artist: artist ?? 'Artist',
    duration: 120,
    bitrateKbps: 320,
    sampleRateHz: 44100,
    channels: 2,
    hasAlbumArt: coverArtId != null,
    coverArtId: coverArtId,
    filePath: filePath,
    downloadedBitrateKbps: downloadedBitrateKbps,
    downloadedQuality: downloadedQuality,
  );
}

Future<void> _insertTrack(
  AppDatabase db,
  String uuid, {
  int? coverArtId,
  bool hasAlbumArt = false,
  String? filePath,
  int? downloadedBitrateKbps,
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
          downloadedQuality: Value(downloadedQuality),
        ),
      );
  await db
      .into(db.trackmetadata)
      .insert(
        TrackmetadataCompanion.insert(
          uuidId: uuid,
          duration: const Value(120),
          bitrateKbps: const Value(320),
          sampleRateHz: const Value(44100),
          channels: const Value(2),
          hasAlbumArt: Value(hasAlbumArt),
          coverArtId: Value(coverArtId),
        ),
      );
}

/// The manager's queue state for [waitForEmission]: the listener is added
/// before the current state is offered.
void Function() Function(void Function(DownloadQueueState value) onValue)
_states(DownloadManager m) => (onValue) {
  void listener() => onValue(m.state);
  m.addListener(listener);
  onValue(m.state);
  return () => m.removeListener(listener);
};

/// The state in which [uuid] has a job that [where] holds for, listening
/// from before [trigger] runs.
Future<DownloadQueueState> _jobState(
  DownloadManager m,
  String uuid,
  bool Function(DownloadJob job) where, {
  FutureOr<void> Function()? trigger,
}) => waitForEmission<DownloadQueueState>(
  subscribe: _states(m),
  matches: (s) => s.jobs.any((j) => j.uuidId == uuid && where(j)),
  trigger: trigger,
);

/// The state in which every one of [uuids] has a finished (completed or
/// failed) job, listening from before [trigger] runs.
Future<DownloadQueueState> _finished(
  DownloadManager m,
  List<String> uuids, {
  FutureOr<void> Function()? trigger,
}) => waitForEmission<DownloadQueueState>(
  subscribe: _states(m),
  matches: (s) => uuids.every(
    (u) => s.jobs.any((j) => j.uuidId == u && (j.isCompleted || j.isFailed)),
  ),
  trigger: trigger,
);

/// Completes once no job of [m] is queued or active. Registers no teardown,
/// so a teardown may await it.
Future<void> _idle(DownloadManager m) {
  final done = Completer<void>();
  void check() {
    if (!done.isCompleted &&
        !m.state.jobs.any((j) => j.isActive || j.isQueued)) {
      done.complete();
    }
  }

  m.addListener(check);
  check();
  return done.future.whenComplete(() => m.removeListener(check));
}

/// Records `queue empty` in [order] (and runs [atClear]) at the first
/// notification in which the manager's job list is empty; it is not now.
Future<void> _recordFirstEmpty(
  DownloadManager m,
  List<String> order, {
  void Function()? atClear,
}) => waitForEmission<DownloadQueueState>(
  subscribe: _states(m),
  matches: (s) {
    if (s.jobs.isNotEmpty) return false;
    order.add('queue empty');
    atClear?.call();
    return true;
  },
);

/// Runs [body] with every `File` of path [sentinel] answering `exists()`
/// through [exists]; its `existsSync()` fails. Other paths are real files,
/// made in the zone outside the override.
Future<T> _withHeldExists<T>(
  String sentinel,
  Future<bool> Function() exists,
  Future<T> Function() body,
) {
  final outer = Zone.current;
  return IOOverrides.runZoned(
    body,
    createFile: (path) => path == sentinel
        ? _HeldExistsFile(path, exists)
        : outer.run(() => File(path)),
  );
}

/// Counts every UPDATE that sets a non-null `tracks.file_path` (a recorded
/// download; inserts are not counted) from now on, so a test can show a worker
/// never recorded its file even when a later clean-up step cleared the row
/// again.
Future<Future<int> Function()> _countFilePathWrites(AppDatabase db) async {
  await db.customStatement(
    'CREATE TEMP TABLE file_path_writes (uuid_id TEXT NOT NULL)',
  );
  await db.customStatement(
    'CREATE TEMP TRIGGER count_file_path_writes AFTER UPDATE OF file_path '
    'ON main.tracks WHEN NEW.file_path IS NOT NULL BEGIN '
    'INSERT INTO file_path_writes VALUES (NEW.uuid_id); END',
  );
  return () async =>
      (await db
              .customSelect('SELECT COUNT(*) AS n FROM file_path_writes')
              .getSingle())
          .read<int>('n');
}

class _StreamingClient extends http.BaseClient {
  _StreamingClient(this.stream);

  final Stream<List<int>> stream;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    return http.StreamedResponse(
      stream,
      200,
      contentLength: 10,
      headers: {'x-audio-extension': 'mp3'},
    );
  }
}

/// The real downloader, whose every return is recorded (as
/// `worker returned` in [order]) before the pool is handed it.
class _JoinedDownloader extends TrackDownloader {
  _JoinedDownloader({
    required super.db,
    required super.coverArtStore,
    required super.directoryProvider,
    required super.apiClient,
    required super.ownedFileCleanup,
    required this.order,
  });

  final List<String> order;
  final _returned = Completer<DownloadOutcome?>();

  /// The first download's return (null when it threw).
  Future<DownloadOutcome?> get returned => _returned.future;

  @override
  Future<DownloadOutcome> download({
    required DownloadJob job,
    required bool Function() generationCheck,
    required void Function(double progress) onProgress,
    required void Function(Future<void> Function() canceller) registerCanceller,
    required void Function() unregisterCanceller,
    bool Function()? isCancelled,
  }) async {
    DownloadOutcome? outcome;
    try {
      outcome = await super.download(
        job: job,
        generationCheck: generationCheck,
        onProgress: onProgress,
        registerCanceller: registerCanceller,
        unregisterCanceller: unregisterCanceller,
        isCancelled: isCancelled,
      );
      return outcome;
    } finally {
      order.add('worker returned');
      if (!_returned.isCompleted) _returned.complete(outcome);
    }
  }
}

/// Records each path batch the manager enqueues for clean-up, and enqueues
/// nothing.
class _BatchRecordingCleanup extends OwnedFileCleanup {
  _BatchRecordingCleanup({
    required super.db,
    required super.documentsDirectory,
  });

  final batches = <List<String>>[];

  @override
  Future<List<int>> enqueueInTransaction(
    Iterable<String> paths, {
    required String? localBindingId,
  }) async {
    batches.add(List.of(paths));
    return const [];
  }
}

/// Gives every enqueued path a row id and keeps each of those rows: every
/// attempt answers [OwnedCleanupOutcome.failed], as when a file cannot be
/// unlinked.
class _KeepingCleanup extends OwnedFileCleanup {
  _KeepingCleanup({required super.db, required super.documentsDirectory});

  var _nextId = 0;

  @override
  Future<List<int>> enqueueInTransaction(
    Iterable<String> paths, {
    required String? localBindingId,
  }) async => [for (final _ in paths) ++_nextId];

  @override
  Future<Map<int, OwnedCleanupOutcome>> cleanRows(
    Iterable<int> ids, {
    required String? bindingToken,
  }) async => {for (final id in ids) id: OwnedCleanupOutcome.failed};
}

/// A file whose `exists()` the test answers; `existsSync()` fails.
class _HeldExistsFile implements File {
  _HeldExistsFile(this.path, this._exists);

  @override
  final String path;
  final Future<bool> Function() _exists;

  @override
  Future<bool> exists() => _exists();

  @override
  bool existsSync() => throw StateError('existsSync() blocks the event loop');

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

/// A real file that records the sink [openWrite] hands out.
class _SinkRecordingFile implements File {
  _SinkRecordingFile(this._real, this._sinks);

  final File _real;
  final List<IOSink> _sinks;

  @override
  String get path => _real.path;

  @override
  Future<bool> exists() => _real.exists();

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) =>
      _real.delete(recursive: recursive);

  @override
  Future<File> rename(String newPath) => _real.rename(newPath);

  @override
  IOSink openWrite({FileMode mode = FileMode.write, Encoding encoding = utf8}) {
    final sink = _real.openWrite(mode: mode, encoding: encoding);
    _sinks.add(sink);
    return sink;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

void main() {
  late AppDatabase db;
  late Directory tempDir;
  late LocalCoverArtStore coverStore;
  late SwapClient transport;
  late ApiClient api;

  setUp(() async {
    // Closed by the teardown below, before the folder is deleted.
    db = testDatabase(closeAtEnd: false);
    tempDir = await Directory.systemTemp.createTemp('download-manager-test');
    // Default mock — overridden per-test via buildManager(client: ...).
    transport = SwapClient(
      MockClient((_) async => http.Response.bytes([7], 200)),
    );
    api = testApiClient('http://test:8080', transport);
    coverStore = await LocalCoverArtStore.create(
      directoryProvider: () async => tempDir,
      apiClient: api,
    );
  });

  tearDown(() async {
    await db.close();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  /// Installs [client] as the ApiClient transport for this test and returns
  /// a DownloadManager wired to it.
  DownloadManager buildManager({
    required http.Client client,
    bool Function()? isOfflineFn,
    void Function()? onNetworkFailure,
    OwnedFileCleanup? ownedFileCleanup,
    TrackDownloader? downloader,
    int deleteChunkSize = 200,
    void Function()? onOwnedCleanupPending,
  }) {
    transport.inner = client;
    return DownloadManager(
      apiClient: api,
      db: db,
      coverArtStore: coverStore,
      directoryProvider: () async => tempDir,
      isOfflineFn: isOfflineFn,
      onNetworkFailure: onNetworkFailure,
      ownedFileCleanup: ownedFileCleanup,
      downloader: downloader,
      deleteChunkSize: deleteChunkSize,
      onOwnedCleanupPending: onOwnedCleanupPending,
    );
  }

  /// [buildManager] with a [_JoinedDownloader] on the same database, cover
  /// store, folder, API and clean-up, recording into [order].
  ({DownloadManager manager, _JoinedDownloader downloader}) buildJoined({
    required http.Client client,
    required List<String> order,
  }) {
    final cleanup = OwnedFileCleanup(
      db: db,
      documentsDirectory: () async => tempDir,
    );
    final downloader = _JoinedDownloader(
      db: db,
      coverArtStore: coverStore,
      directoryProvider: () async => tempDir,
      apiClient: api,
      ownedFileCleanup: cleanup,
      order: order,
    );
    final manager = buildManager(
      client: client,
      ownedFileCleanup: cleanup,
      downloader: downloader,
    );
    return (manager: manager, downloader: downloader);
  }

  /// A response body the test scripts, with no delay; closed at the end.
  StreamController<List<int>> scriptedBody({void Function()? onListen}) {
    final body = StreamController<List<int>>(onListen: onListen);
    addTearDown(() {
      if (!body.isClosed) unawaited(body.close());
    });
    return body;
  }

  test(
    'deleteDownloadsForUuids clears every download column for all uuids',
    () async {
      await _insertTrack(
        db,
        'a',
        filePath: p.join(tempDir.path, 'a.mp3'),
        downloadedBitrateKbps: 320,
        downloadedQuality: '320',
      );
      await _insertTrack(
        db,
        'b',
        filePath: p.join(tempDir.path, 'b.mp3'),
        downloadedBitrateKbps: 256,
        downloadedQuality: '256',
      );
      // file_size_bytes isn't covered by _insertTrack — set it so we can assert
      // it is cleared too.
      await (db.update(db.tracks)..where((t) => t.uuidId.isIn(['a', 'b'])))
          .write(const TracksCompanion(fileSizeBytes: Value(1000)));

      final manager = buildManager(
        client: MockClient((_) async => http.Response.bytes([1], 200)),
      );
      await manager.deleteDownloadsForUuids(['a', 'b']);

      for (final uuid in ['a', 'b']) {
        final row = await (db.select(
          db.tracks,
        )..where((t) => t.uuidId.equals(uuid))).getSingle();
        expect(row.filePath, isNull, reason: '$uuid file_path');
        expect(row.downloadedBitrateKbps, isNull, reason: '$uuid bitrate');
        expect(row.fileSizeBytes, isNull, reason: '$uuid size');
        expect(row.downloadedQuality, isNull, reason: '$uuid quality');
      }
    },
  );

  test('deleteDownloadsForUuids handles cleanup in multiple chunks', () async {
    final uuids = List.generate(5, (i) => 'bulk-$i');
    await db.batch((batch) {
      for (final uuid in uuids) {
        batch.insert(
          db.tracks,
          TracksCompanion.insert(
            uuidId: uuid,
            createdAt: 0,
            lastUpdated: 0,
            revision: 1,
            filePath: Value(p.join(tempDir.path, '$uuid.mp3')),
            downloadedBitrateKbps: const Value(320),
            fileSizeBytes: const Value(1000),
            downloadedQuality: const Value('320'),
          ),
        );
      }
    });

    final cleanup = _BatchRecordingCleanup(
      db: db,
      documentsDirectory: () async => tempDir,
    );
    final manager = buildManager(
      client: MockClient((_) async => http.Response.bytes([1], 200)),
      ownedFileCleanup: cleanup,
      deleteChunkSize: 2,
    );
    addTearDown(manager.dispose);
    final initialVersion = manager.downloadStatusVersion.value;

    await manager.deleteDownloadsForUuids(uuids);

    String path(int i) => p.join(tempDir.path, 'bulk-$i.mp3');
    expect(cleanup.batches, [
      [path(0), path(1)],
      [path(2), path(3)],
      [path(4)],
    ]);
    final rows = await db.select(db.tracks).get();
    expect(rows, hasLength(uuids.length));
    expect(rows.every((row) => row.filePath == null), isTrue);
    expect(rows.every((row) => row.downloadedBitrateKbps == null), isTrue);
    expect(rows.every((row) => row.fileSizeBytes == null), isTrue);
    expect(rows.every((row) => row.downloadedQuality == null), isTrue);
    expect(manager.downloadStatusVersion.value, initialVersion + 1);
  });

  test('a chunk that fails after earlier chunks committed still requests the '
      'clean-up they kept and bumps the download status', () async {
    // Only the first track has a file, so the first chunk is the one that
    // keeps a clean-up row; the third chunk's update is refused.
    await _insertTrack(
      db,
      'u1',
      filePath: p.join(tempDir.path, 'u1.mp3'),
      downloadedBitrateKbps: 320,
      downloadedQuality: '320',
    );
    await _insertTrack(db, 'u2');
    await _insertTrack(db, 'u3');
    await db.customStatement(
      'CREATE TEMP TRIGGER refuse_u3_update BEFORE UPDATE ON main.tracks '
      "WHEN OLD.uuid_id = 'u3' BEGIN SELECT RAISE(ABORT, 'refused'); END",
    );
    var pendingCalls = 0;
    final manager = buildManager(
      client: MockClient((_) async => http.Response.bytes([1], 200)),
      ownedFileCleanup: _KeepingCleanup(
        db: db,
        documentsDirectory: () async => tempDir,
      ),
      deleteChunkSize: 1,
      onOwnedCleanupPending: () => pendingCalls++,
    );
    addTearDown(manager.dispose);
    final initialVersion = manager.downloadStatusVersion.value;

    await expectLater(
      manager.deleteDownloadsForUuids(['u1', 'u2', 'u3']),
      throwsA(anything),
    );

    final u1 = await (db.select(
      db.tracks,
    )..where((t) => t.uuidId.equals('u1'))).getSingle();
    expect(u1.filePath, isNull, reason: 'the first chunk was committed');
    expect(pendingCalls, 1);
    expect(manager.downloadStatusVersion.value, initialVersion + 1);
  });

  test('a deleteChunkSize above the bound of one SQL statement is refused', () {
    final client = MockClient((_) async => http.Response.bytes([1], 200));
    final atBound = buildManager(
      client: client,
      deleteChunkSize: DownloadManager.maxDeleteChunkSize,
    );
    addTearDown(atBound.dispose);
    expect(
      () => buildManager(
        client: client,
        deleteChunkSize: DownloadManager.maxDeleteChunkSize + 1,
      ),
      throwsA(
        isA<ArgumentError>().having((e) => e.name, 'name', 'deleteChunkSize'),
      ),
    );
  });

  test('enqueueTracks rejects invalid quality', () async {
    final manager = buildManager(
      client: MockClient((_) async => http.Response.bytes([1], 200)),
    );
    addTearDown(manager.dispose);

    expect(
      () => manager.enqueueTracks([_track('a')], quality: 'lossless-MQA'),
      throwsArgumentError,
    );
  });

  test('downloads a track and persists file_path', () async {
    await _insertTrack(db, 'abc');
    final requests = <Uri>[];
    final manager = buildManager(
      client: MockClient((req) async {
        requests.add(req.url);
        return http.Response.bytes(
          [1, 2, 3, 4],
          200,
          headers: {'x-audio-bitrate-kbps': '320'},
        );
      }),
    );
    addTearDown(manager.dispose);

    await _finished(manager, [
      'abc',
    ], trigger: () => manager.enqueueTracks([_track('abc')], quality: '320'));
    expect(requests.single.path, '/tracks/abc/stream');
    expect(requests.single.queryParameters['quality'], '320');

    final job = manager.snapshot().first;
    expect(job.isCompleted, isTrue);
    expect((job.status as Completed).sizeBytes, 4);

    final row = await (db.select(
      db.tracks,
    )..where((t) => t.uuidId.equals('abc'))).getSingle();
    expect(row.filePath, isNotNull);
    expect(disk(tempDir, row.filePath!).existsSync(), isTrue);
    expect(await disk(tempDir, row.filePath!).readAsBytes(), [1, 2, 3, 4]);
    // Bitrate from server header persisted.
    expect(row.downloadedBitrateKbps, 320);
  });

  test(
    'resetAndDeleteFiles deletes completed files and clears job history',
    () async {
      await _insertTrack(db, 'abc');
      final manager = buildManager(
        client: MockClient((_) async => http.Response.bytes([1, 2, 3], 200)),
      );
      addTearDown(manager.dispose);

      await _finished(manager, [
        'abc',
      ], trigger: () => manager.enqueueTracks([_track('abc')], quality: '320'));
      final path = (await db.select(db.tracks).getSingle()).filePath!;
      expect(disk(tempDir, path).existsSync(), isTrue);
      expect(manager.snapshot(), hasLength(1));

      await manager.resetAndDeleteFiles();

      expect(manager.snapshot(), isEmpty);
      expect(disk(tempDir, path).existsSync(), isFalse);
      expect(Directory(p.join(tempDir.path, 'tracks')).existsSync(), isFalse);
    },
  );

  test(
    'resetAndDeleteFiles cancels active workers before they persist',
    () async {
      await _insertTrack(db, 'active');
      final order = <String>[];
      final listened = Completer<void>();
      final stream = StreamController<List<int>>(
        onListen: listened.complete,
        onCancel: () => order.add('response cancelled'),
      );
      addTearDown(() {
        if (!stream.isClosed) unawaited(stream.close());
      });
      final (:manager, :downloader) = buildJoined(
        client: _StreamingClient(stream.stream),
        order: order,
      );
      addTearDown(manager.dispose);

      await manager.enqueueTracks([_track('active')], quality: originalQuality);
      await listened.future;
      await _jobState(manager, 'active', (j) {
        final s = j.status;
        return s is Active && s.progress > 0;
      }, trigger: () => stream.add([1, 2, 3]));

      final cleared = _recordFirstEmpty(manager, order);
      await manager.resetAndDeleteFiles().whenComplete(
        () => order.add('reset done'),
      );
      await stream.close();
      await downloader.returned;
      await cleared;

      expect(order, [
        'response cancelled',
        'worker returned',
        'queue empty',
        'reset done',
      ]);

      final row = await db.select(db.tracks).getSingle();
      expect(row.filePath, isNull);
      expect(manager.snapshot(), isEmpty);
      expect(Directory(p.join(tempDir.path, 'tracks')).existsSync(), isFalse);
    },
  );

  test('reset before rename leaves no files and no file_path row', () async {
    await _insertTrack(db, 'abc');
    final order = <String>[];
    final (:manager, :downloader) = buildJoined(
      client: MockClient((_) async => http.Response.bytes([1, 2, 3], 200)),
      order: order,
    );
    addTearDown(manager.dispose);

    // Block the worker just before it renames the partial into place. Then
    // trigger reset; once reset completes, release the worker so it observes
    // the bumped generation and aborts the commit.
    final hookEntered = Completer<void>();
    final releaseHook = Completer<void>();
    addTearDown(() {
      if (!releaseHook.isCompleted) releaseHook.complete();
    });
    manager.testHookBeforeRename = (_) async {
      if (!hookEntered.isCompleted) hookEntered.complete();
      await releaseHook.future;
    };
    // Reached only after the partial was renamed into place.
    var renamed = false;
    manager.testHookBeforeDbWrite = (_) async => renamed = true;

    await manager.enqueueTracks([_track('abc')], quality: '320');
    await hookEntered.future;

    // Kick off the reset; it must finish even though the worker is paused
    // mid-commit (the partial download was already drained). The reset
    // bumps the generation before its call returns (the first statement of
    // WorkerPool.reset, reached with no suspension), so the hook is
    // released at once: no wait, and no order left to timing.
    final cleared = _recordFirstEmpty(manager, order);
    final resetFuture = manager.resetAndDeleteFiles().whenComplete(
      () => order.add('reset done'),
    );
    releaseHook.complete();
    await resetFuture;
    await downloader.returned;
    await cleared;
    expect(order, ['worker returned', 'queue empty', 'reset done']);

    // The reset's own wipe would hide a late commit; the worker must not
    // have moved the file into place at all.
    expect(renamed, isFalse, reason: 'the rename was refused');
    final row = await db.select(db.tracks).getSingle();
    expect(row.filePath, isNull);
    expect(Directory(p.join(tempDir.path, 'tracks')).existsSync(), isFalse);
  });

  test(
    'reset between rename and DB write deletes the orphan destination file',
    () async {
      await _insertTrack(db, 'abc');
      final order = <String>[];
      final (:manager, :downloader) = buildJoined(
        client: MockClient((_) async => http.Response.bytes([1, 2, 3], 200)),
        order: order,
      );
      addTearDown(manager.dispose);

      final hookEntered = Completer<void>();
      final releaseHook = Completer<void>();
      addTearDown(() {
        if (!releaseHook.isCompleted) releaseHook.complete();
      });
      manager.testHookBeforeDbWrite = (_) async {
        if (!hookEntered.isCompleted) hookEntered.complete();
        await releaseHook.future;
      };

      await manager.enqueueTracks([_track('abc')], quality: '320');
      await hookEntered.future;

      // At this point the rename has happened — the destination file exists
      // but no DB row references it yet.
      final tracksDir = Directory(p.join(tempDir.path, 'tracks'));
      final renamed = tracksDir
          .listSync()
          .whereType<File>()
          .where((f) => !f.path.endsWith('.partial'))
          .toList();
      expect(renamed, hasLength(1));
      final destinationPath = renamed.first.path;
      final fileWrites = await _countFilePathWrites(db);

      // Whether the orphan is still there when the queue is cleared, before
      // the reset's folder deletion could hide it.
      bool? orphanAtClear;
      final cleared = _recordFirstEmpty(
        manager,
        order,
        atClear: () => orphanAtClear = File(destinationPath).existsSync(),
      );
      // The reset bumps the generation before its call returns, so the
      // hook is released at once (no wait).
      final resetFuture = manager.resetAndDeleteFiles().whenComplete(
        () => order.add('reset done'),
      );
      releaseHook.complete();
      await resetFuture;
      await downloader.returned;
      await cleared;
      expect(order, ['worker returned', 'queue empty', 'reset done']);
      expect(
        orphanAtClear,
        isFalse,
        reason: 'the commit guard removed the orphan itself',
      );

      // The reset's delete of the recorded files could not have caught this
      // file (no row named it at reset time). The commit guard must have
      // cleaned it up, and never recorded it (the reset's wipe would hide a
      // row written late).
      expect(await fileWrites(), 0, reason: 'the DB write was refused');
      expect(File(destinationPath).existsSync(), isFalse);
      final row = await db.select(db.tracks).getSingle();
      expect(row.filePath, isNull);
    },
  );

  test('reset waits for a post-stream worker before deleting files', () async {
    await _insertTrack(db, 'abc');
    final order = <String>[];
    final (:manager, :downloader) = buildJoined(
      client: MockClient((_) async => http.Response.bytes([1, 2, 3], 200)),
      order: order,
    );

    final hookEntered = Completer<void>();
    final releaseHook = Completer<void>();
    addTearDown(() {
      if (!releaseHook.isCompleted) releaseHook.complete();
      manager.dispose();
    });
    manager.testHookBeforeDbWrite = (_) async {
      if (!hookEntered.isCompleted) hookEntered.complete();
      await releaseHook.future;
    };

    await manager.enqueueTracks([_track('abc')], quality: '320');
    await hookEntered.future;

    var resetCompleted = false;
    final cleared = _recordFirstEmpty(manager, order);
    final resetFuture = manager.resetAndDeleteFiles().whenComplete(
      () => order.add('reset done'),
    );
    unawaited(resetFuture.whenComplete(() => resetCompleted = true));
    // A reset that did not wait for the worker would clear the queue next,
    // with no I/O in between: a drained event queue (not a clock) is enough
    // for it to show. The file deletion after it needs real I/O, so the
    // cleared queue is the check, not only the completion.
    await pumpEventQueue();

    expect(
      manager.snapshot(),
      isNotEmpty,
      reason: 'the reset is still waiting for the worker',
    );
    expect(resetCompleted, isFalse);

    releaseHook.complete();
    await resetFuture;
    await downloader.returned;
    await cleared;
    expect(order, ['worker returned', 'queue empty', 'reset done']);

    final row = await db.select(db.tracks).getSingle();
    expect(row.filePath, isNull);
    expect(Directory(p.join(tempDir.path, 'tracks')).existsSync(), isFalse);
  });

  test(
    'enqueueTracks yields the event loop before completing (async I/O)',
    () async {
      // Proves the existence check is genuinely async: a microtask interleaved
      // between calling enqueueTracks and awaiting it must observe the call as
      // not-yet-complete. A blocking existsSync() would complete synchronously
      // and the interleaved flag would already be true.
      final manager = buildManager(
        client: MockClient((_) async => http.Response.bytes([1], 200)),
      );
      addTearDown(manager.dispose);

      final filePath = p.join(tempDir.path, 'present.audio');
      final probeEntered = Completer<void>();
      final answer = Completer<bool>();
      addTearDown(() {
        if (!answer.isCompleted) answer.complete(true);
      });
      await _withHeldExists(
        filePath,
        () {
          if (!probeEntered.isCompleted) probeEntered.complete();
          return answer.future;
        },
        () async {
          var completed = false;
          final future = manager
              .enqueueTracks([
                _track('present').copyWithFilePath(filePath),
              ], quality: '320')
              .then((_) => completed = true);
          // Whichever comes first: the awaited existence check, or the end of a
          // call that never awaited one.
          await Future.any([probeEntered.future, future]);
          expect(
            probeEntered.isCompleted,
            isTrue,
            reason: 'the existence check is the awaited exists()',
          );
          expect(
            completed,
            isFalse,
            reason: 'enqueueTracks must yield between sync setup and async I/O',
          );
          answer.complete(true);
          await future;
          expect(completed, isTrue);
          expect(manager.snapshot(), isEmpty);
        },
      );
    },
  );

  test('transcoded response (m4a header) saves as .m4a', () async {
    await _insertTrack(db, 'abc');
    final manager = buildManager(
      client: MockClient(
        (_) async => http.Response.bytes(
          [1],
          200,
          headers: {'x-audio-extension': 'm4a'},
        ),
      ),
    );
    addTearDown(manager.dispose);

    await _finished(manager, [
      'abc',
    ], trigger: () => manager.enqueueTracks([_track('abc')], quality: '128'));

    final row = await (db.select(
      db.tracks,
    )..where((t) => t.uuidId.equals('abc'))).getSingle();
    expect(row.filePath, endsWith('.m4a'));
  });

  test(
    'passthrough response on transcoded quality keeps the source extension',
    () async {
      // Backend returns the original MP3 when the source is already at or
      // below the requested bitrate. The saved file must use the header's
      // extension — assuming `.m4a` here would mislabel the bytes.
      await _insertTrack(db, 'abc');
      final manager = buildManager(
        client: MockClient(
          (_) async => http.Response.bytes(
            [1, 2, 3],
            200,
            headers: {'x-audio-extension': 'mp3', 'x-audio-bitrate-kbps': '96'},
          ),
        ),
      );
      addTearDown(manager.dispose);

      await _finished(manager, [
        'abc',
      ], trigger: () => manager.enqueueTracks([_track('abc')], quality: '320'));

      final row = await (db.select(
        db.tracks,
      )..where((t) => t.uuidId.equals('abc'))).getSingle();
      expect(row.filePath, endsWith('.mp3'));
    },
  );

  test(
    'original quality uses X-Audio-Extension header for extension',
    () async {
      await _insertTrack(db, 'abc');
      final manager = buildManager(
        client: MockClient(
          (_) async => http.Response.bytes(
            [1, 2],
            200,
            headers: {'x-audio-extension': 'flac'},
          ),
        ),
      );
      addTearDown(manager.dispose);

      await _finished(
        manager,
        ['abc'],
        trigger: () =>
            manager.enqueueTracks([_track('abc')], quality: originalQuality),
      );

      final row = await (db.select(
        db.tracks,
      )..where((t) => t.uuidId.equals('abc'))).getSingle();
      expect(row.filePath, endsWith('.flac'));
    },
  );

  test(
    'stores downloaded_bitrate_kbps from X-Audio-Bitrate-Kbps header',
    () async {
      await _insertTrack(db, 'abc');
      final manager = buildManager(
        client: MockClient(
          (_) async => http.Response.bytes(
            [1],
            200,
            headers: {'x-audio-bitrate-kbps': '96'},
          ),
        ),
      );
      addTearDown(manager.dispose);

      await _finished(manager, [
        'abc',
      ], trigger: () => manager.enqueueTracks([_track('abc')], quality: '320'));

      final row = await (db.select(
        db.tracks,
      )..where((t) => t.uuidId.equals('abc'))).getSingle();
      expect(row.downloadedBitrateKbps, 96);
    },
  );

  test('downloaded_bitrate_kbps is null when header absent', () async {
    await _insertTrack(db, 'abc');
    final manager = buildManager(
      client: MockClient((_) async => http.Response.bytes([1], 200)),
    );
    addTearDown(manager.dispose);

    await _finished(manager, [
      'abc',
    ], trigger: () => manager.enqueueTracks([_track('abc')], quality: '320'));

    final row = await (db.select(
      db.tracks,
    )..where((t) => t.uuidId.equals('abc'))).getSingle();
    expect(row.downloadedBitrateKbps, isNull);
  });

  test('original quality falls back to .audio when header absent', () async {
    await _insertTrack(db, 'abc');
    final manager = buildManager(
      client: MockClient((_) async => http.Response.bytes([1], 200)),
    );
    addTearDown(manager.dispose);

    await _finished(
      manager,
      ['abc'],
      trigger: () =>
          manager.enqueueTracks([_track('abc')], quality: originalQuality),
    );

    final row = await (db.select(
      db.tracks,
    )..where((t) => t.uuidId.equals('abc'))).getSingle();
    expect(row.filePath, endsWith('.audio'));
  });

  test('uses no quality query for the original preset', () async {
    await _insertTrack(db, 'abc');
    final requests = <Uri>[];
    final manager = buildManager(
      client: MockClient((req) async {
        requests.add(req.url);
        return http.Response.bytes([1], 200);
      }),
    );
    addTearDown(manager.dispose);

    await _finished(
      manager,
      ['abc'],
      trigger: () =>
          manager.enqueueTracks([_track('abc')], quality: originalQuality),
    );
    expect(requests.single.queryParameters, isEmpty);
  });

  test('enqueueTracks dedupes the same uuid within one batch', () async {
    await _insertTrack(db, 'abc');
    final manager = buildManager(
      client: MockClient((_) async => http.Response.bytes([1, 2, 3], 200)),
      isOfflineFn: () => true, // the job stays queued
    );
    addTearDown(manager.dispose);

    await manager.enqueueTracks([
      _track('abc'),
      _track('abc'),
      _track('abc'),
    ], quality: '320');

    expect(
      manager.snapshot(),
      hasLength(1),
      reason:
          'duplicate uuids in a single batch must collapse to one job — '
          'otherwise two workers would race on the same partial path',
    );
  });

  // The per-uuid dedupe holds across overlapping calls. The first call
  // awaits a file check (its already-downloaded track) while the second
  // queues x; the first must not queue x again on resuming.
  test('overlapping enqueue calls queue one job per uuid', () async {
    final existingPath = p.join(tempDir.path, 'existing.audio');
    await _insertTrack(db, 'old', filePath: existingPath);
    await _insertTrack(db, 'x');
    final manager = buildManager(
      client: MockClient((_) async => http.Response.bytes([1], 200)),
      isOfflineFn: () => true, // jobs stay queued
    );
    addTearDown(manager.dispose);

    final probeEntered = Completer<void>();
    final answer = Completer<bool>();
    addTearDown(() {
      if (!answer.isCompleted) answer.complete(true);
    });
    await _withHeldExists(
      existingPath,
      () {
        if (!probeEntered.isCompleted) probeEntered.complete();
        return answer.future;
      },
      () async {
        final first = manager.enqueueTracks([
          _track('old').copyWithFilePath(existingPath),
          _track('x'),
        ], quality: '320');
        // The first call is held on old's file check while the second queues x.
        await probeEntered.future;
        await manager.enqueueTracks([_track('x')], quality: '320');
        answer.complete(true);
        await first;
      },
    );

    expect(
      manager.snapshot().map((j) => j.uuidId),
      ['x'],
      reason: 'one job for x; old is already downloaded',
    );
  });

  test('skips tracks already downloaded', () async {
    final existingPath = p.join(tempDir.path, 'existing.audio');
    await _insertTrack(db, 'abc', filePath: existingPath);

    final manager = buildManager(
      client: MockClient((_) async => http.Response.bytes([1], 200)),
    );
    addTearDown(manager.dispose);

    await _withHeldExists(
      existingPath,
      () async => true,
      () => manager.enqueueTracks([
        _track('abc').copyWithFilePath(existingPath),
      ], quality: '320'),
    );
    expect(manager.snapshot(), isEmpty);
  });

  test(
    'enqueueTracks default path skips already-downloaded tracks regardless of '
    'requested quality',
    () async {
      // Track is on disk at 128 kbps but the caller asks for 320 — the
      // default-quality download path must preserve the existing file (this
      // is the documented contract; the explicit-quality path is what
      // re-downloads).
      final existingPath = p.join(tempDir.path, 'existing.audio');
      await File(existingPath).writeAsBytes([9, 9]);
      await _insertTrack(
        db,
        'abc',
        filePath: existingPath,
        downloadedBitrateKbps: 128,
      );

      var requestCount = 0;
      final manager = buildManager(
        client: MockClient((_) async {
          requestCount++;
          return http.Response.bytes([1], 200);
        }),
      );
      addTearDown(manager.dispose);

      await manager.enqueueTracks([
        _track('abc', filePath: existingPath, downloadedBitrateKbps: 128),
      ], quality: '320');

      expect(manager.snapshot(), isEmpty);
      expect(requestCount, 0);
      // File and bitrate untouched.
      expect(File(existingPath).existsSync(), isTrue);
      final row = await (db.select(
        db.tracks,
      )..where((t) => t.uuidId.equals('abc'))).getSingle();
      expect(row.filePath, existingPath);
      expect(row.downloadedBitrateKbps, 128);
    },
  );

  test('enqueueTracksAtQuality skips when the stored quality matches the '
      'requested one', () async {
    final existingPath = p.join(tempDir.path, 'existing.audio');
    await File(existingPath).writeAsBytes([9, 9]);
    await _insertTrack(
      db,
      'abc',
      filePath: existingPath,
      downloadedBitrateKbps: 320,
      downloadedQuality: '320',
    );

    var requestCount = 0;
    final manager = buildManager(
      client: MockClient((_) async {
        requestCount++;
        return http.Response.bytes([1], 200);
      }),
    );
    addTearDown(manager.dispose);

    await manager.enqueueTracksAtQuality([
      _track(
        'abc',
        filePath: existingPath,
        downloadedBitrateKbps: 320,
        downloadedQuality: '320',
      ),
    ], quality: '320');

    expect(manager.snapshot(), isEmpty);
    expect(requestCount, 0);
    // File and bitrate untouched.
    expect(File(existingPath).existsSync(), isTrue);
    final row = await (db.select(
      db.tracks,
    )..where((t) => t.uuidId.equals('abc'))).getSingle();
    expect(row.filePath, existingPath);
    expect(row.downloadedBitrateKbps, 320);
  });

  test(
    'enqueueTracksAtQuality force:true re-downloads even when quality matches '
    '(stale-refresh use case)',
    () async {
      final existingPath = p.join(tempDir.path, 'tracks', 'existing.audio');
      await Directory(p.dirname(existingPath)).create(recursive: true);
      await File(existingPath).writeAsBytes([9, 9]);
      await _insertTrack(
        db,
        'abc',
        filePath: existingPath,
        downloadedBitrateKbps: 320,
      );

      var requestCount = 0;
      final manager = buildManager(
        client: MockClient((_) async {
          requestCount++;
          return http.Response.bytes([1], 200);
        }),
      );
      addTearDown(manager.dispose);

      // A stale, previously-dismissed copy: downloaded at 4, the track is now
      // at 6, dismissed at 5 (so the second change re-armed it).
      await db.customStatement(
        "UPDATE tracks SET revision = 6, downloaded_at_revision = 4, "
        "stale_dismissed_at_revision = 5, downloaded_quality = '320', "
        "downloaded_codec = 'mp3' WHERE uuid_id = 'abc'",
      );
      expect(
        TrackUI.fromQueryRow(
          (await db.getTrackByUuid('abc')).single,
        ).isStaleDownload,
        isTrue,
      );

      await _finished(
        manager,
        ['abc'],
        trigger: () => manager.enqueueTracksAtQuality(
          [
            _track(
              'abc',
              filePath: existingPath,
              downloadedBitrateKbps: 320,
              downloadedQuality: '320',
            ),
          ],
          quality: '320',
          force: true,
        ),
      );

      expect(requestCount, 1, reason: 'force:true must trigger a real request');
      final job = manager.snapshot().first;
      expect(job.replacesFilePath, existingPath);
      expect(job.isCompleted, isTrue);

      final row = await (db.select(
        db.tracks,
      )..where((t) => t.uuidId.equals('abc'))).getSingle();
      expect(row.downloadedAtRevision, 6);
      expect(row.staleDismissedAtRevision, isNull);
      expect(row.filePath, isNot(p.basename(existingPath)));
      expect(disk(tempDir, row.filePath!).existsSync(), isTrue);
      expect(
        File(existingPath).existsSync(),
        isFalse,
        reason: 'the stale copy is removed once the swap commits',
      );
      expect(
        TrackUI.fromQueryRow(
          (await db.getTrackByUuid('abc')).single,
        ).isStaleDownload,
        isFalse,
      );
    },
  );

  test('a FAILED forced re-download keeps the stale copy, its file and its '
      'columns', () async {
    final existingPath = p.join(tempDir.path, 'existing.audio');
    await File(existingPath).writeAsBytes([9, 9]);
    await _insertTrack(
      db,
      'abc',
      filePath: existingPath,
      downloadedBitrateKbps: 320,
      downloadedQuality: '320',
    );
    await db.customStatement(
      "UPDATE tracks SET revision = 6, downloaded_at_revision = 4, "
      "downloaded_codec = 'mp3', file_size_bytes = 2 WHERE uuid_id = 'abc'",
    );
    final before = await (db.select(
      db.tracks,
    )..where((t) => t.uuidId.equals('abc'))).getSingle();

    final manager = buildManager(
      client: MockClient((_) async => http.Response('gone', 404)),
    );
    addTearDown(manager.dispose);

    await _finished(
      manager,
      ['abc'],
      trigger: () => manager.enqueueTracksAtQuality(
        [
          _track(
            'abc',
            filePath: existingPath,
            downloadedBitrateKbps: 320,
            downloadedQuality: '320',
          ),
        ],
        quality: '320',
        force: true,
      ),
    );

    expect(manager.snapshot().single.isFailed, isTrue);
    final after = await (db.select(
      db.tracks,
    )..where((t) => t.uuidId.equals('abc'))).getSingle();
    expect(after, before, reason: 'the row must be untouched');
    expect(File(existingPath).readAsBytesSync(), [9, 9]);
    expect(
      TrackUI.fromQueryRow(
        (await db.getTrackByUuid('abc')).single,
      ).isStaleDownload,
      isTrue,
    );
    // No stray replacement files left behind.
    final leftovers = Directory(p.join(tempDir.path, 'tracks')).existsSync()
        ? Directory(p.join(tempDir.path, 'tracks')).listSync()
        : const <FileSystemEntity>[];
    expect(leftovers, isEmpty);
  });

  test('enqueueTracksAtQuality deletes stale file and re-downloads when the '
      'stored quality differs', () async {
    final existingPath = p.join(tempDir.path, 'tracks', 'existing.audio');
    await Directory(p.dirname(existingPath)).create(recursive: true);
    await File(existingPath).writeAsBytes([9, 9, 9, 9]);
    await _insertTrack(
      db,
      'abc',
      filePath: existingPath,
      downloadedBitrateKbps: 128,
      downloadedQuality: '128',
    );

    var requestCount = 0;
    final qualities = <String?>[];
    final manager = buildManager(
      client: MockClient((req) async {
        requestCount++;
        qualities.add(req.url.queryParameters['quality']);
        return http.Response.bytes(
          [1, 2, 3, 4],
          200,
          headers: {'x-audio-bitrate-kbps': '320'},
        );
      }),
    );
    addTearDown(manager.dispose);

    await _finished(
      manager,
      ['abc'],
      trigger: () => manager.enqueueTracksAtQuality([
        _track(
          'abc',
          filePath: existingPath,
          downloadedBitrateKbps: 128,
          downloadedQuality: '128',
        ),
      ], quality: '320'),
    );

    // The stale 128 kbps file must be gone.
    expect(File(existingPath).existsSync(), isFalse);
    expect(requestCount, 1);
    expect(qualities, ['320']);
    // The job completed and the row now points at the new 320 kbps file.
    final job = manager.snapshot().first;
    expect(job.isCompleted, isTrue);
    final row = await (db.select(
      db.tracks,
    )..where((t) => t.uuidId.equals('abc'))).getSingle();
    expect(row.filePath, isNotNull);
    expect(row.filePath, isNot(p.basename(existingPath)));
    expect(disk(tempDir, row.filePath!).existsSync(), isTrue);
    expect(row.downloadedBitrateKbps, 320);
  });

  test(
    'enqueueTracksAtQuality always re-downloads when quality is original',
    () async {
      // A copy downloaded at a bitrate preset must NOT match a request for
      // `original`: picking "Download at Original" on a 320 kbps copy
      // re-downloads it.
      final existingPath = p.join(tempDir.path, 'tracks', 'existing.audio');
      await Directory(p.dirname(existingPath)).create(recursive: true);
      await File(existingPath).writeAsBytes([5, 5, 5]);
      await _insertTrack(
        db,
        'abc',
        filePath: existingPath,
        downloadedBitrateKbps: 320,
        downloadedQuality: '320',
      );

      var requestCount = 0;
      final qualityKeys = <bool>[];
      final manager = buildManager(
        client: MockClient((req) async {
          requestCount++;
          qualityKeys.add(req.url.queryParameters.containsKey('quality'));
          return http.Response.bytes(
            [7, 7, 7],
            200,
            headers: {'x-audio-extension': 'flac'},
          );
        }),
      );
      addTearDown(manager.dispose);

      await _finished(
        manager,
        ['abc'],
        trigger: () => manager.enqueueTracksAtQuality([
          _track(
            'abc',
            filePath: existingPath,
            downloadedBitrateKbps: 320,
            downloadedQuality: '320',
          ),
        ], quality: originalQuality),
      );

      expect(File(existingPath).existsSync(), isFalse);
      expect(requestCount, 1);
      expect(qualityKeys, [false], reason: 'no quality query for original');
      final row = await (db.select(
        db.tracks,
      )..where((t) => t.uuidId.equals('abc'))).getSingle();
      expect(row.filePath, isNotNull);
      expect(row.filePath, isNot(p.basename(existingPath)));
    },
  );

  test(
    'enqueueTracksAtQuality is idempotent for passthrough downloads',
    () async {
      // Source is 96 kbps; user asks for "Download at 320". The backend
      // (correctly) returns the 96 kbps original, so the stored
      // downloaded_bitrate_kbps is 96 but downloaded_quality is '320'. A
      // second "Download at 320" must NOT delete and redownload — the file
      // already represents what the user asked for.
      await _insertTrack(db, 'abc');
      var requestCount = 0;
      final qualities = <String?>[];
      final secondRequest = Completer<void>();
      final manager = buildManager(
        client: MockClient((req) async {
          requestCount++;
          qualities.add(req.url.queryParameters['quality']);
          if (requestCount == 2) secondRequest.complete();
          return http.Response.bytes(
            [1, 2, 3],
            200,
            headers: {'x-audio-bitrate-kbps': '96', 'x-audio-extension': 'mp3'},
          );
        }),
      );
      addTearDown(manager.dispose);

      // First call downloads.
      await _finished(
        manager,
        ['abc'],
        trigger: () =>
            manager.enqueueTracksAtQuality([_track('abc')], quality: '320'),
      );
      expect(requestCount, 1);
      expect(qualities, ['320']);

      final firstRow = await (db.select(
        db.tracks,
      )..where((t) => t.uuidId.equals('abc'))).getSingle();
      expect(firstRow.filePath, isNotNull);
      expect(firstRow.downloadedBitrateKbps, 96);
      expect(firstRow.downloadedQuality, '320');
      final firstPath = firstRow.filePath!;

      // Rehydrate the TrackUI from the stored row so the second call sees the
      // stored downloaded_quality.
      final rehydrated = _track(
        'abc',
        filePath: firstRow.filePath,
        downloadedBitrateKbps: firstRow.downloadedBitrateKbps,
        downloadedQuality: firstRow.downloadedQuality,
      );
      manager.clearFinished();

      // Second call must be a no-op. A job it queued would send a request:
      // wait for that request before counting.
      await manager.enqueueTracksAtQuality([rehydrated], quality: '320');
      if (manager.snapshot().isNotEmpty) await secondRequest.future;

      expect(requestCount, 1, reason: 'no second download should fire');
      expect(disk(tempDir, firstPath).existsSync(), isTrue);
      final secondRow = await (db.select(
        db.tracks,
      )..where((t) => t.uuidId.equals('abc'))).getSingle();
      expect(secondRow.filePath, firstPath);
    },
  );

  test(
    'enqueueTracksAtQuality replaces finished history for the same uuid',
    () async {
      await _insertTrack(db, 'abc');
      final requestedQualities = <String?>[];
      final manager = buildManager(
        client: MockClient((req) async {
          requestedQualities.add(req.url.queryParameters['quality']);
          return http.Response.bytes(
            [requestedQualities.length],
            200,
            headers: {
              'x-audio-bitrate-kbps': requestedQualities.length == 1
                  ? '128'
                  : '320',
              'x-audio-extension': 'mp3',
            },
          );
        }),
      );
      addTearDown(manager.dispose);

      await _finished(
        manager,
        ['abc'],
        trigger: () =>
            manager.enqueueTracksAtQuality([_track('abc')], quality: '128'),
      );

      final firstRow = await (db.select(
        db.tracks,
      )..where((t) => t.uuidId.equals('abc'))).getSingle();
      expect(firstRow.filePath, isNotNull);

      // The finished 128 job is still listed: wait for the 320 one.
      await _jobState(
        manager,
        'abc',
        (j) => j.quality == '320' && (j.isCompleted || j.isFailed),
        trigger: () => manager.enqueueTracksAtQuality([
          _track(
            'abc',
            filePath: firstRow.filePath,
            downloadedBitrateKbps: firstRow.downloadedBitrateKbps,
            downloadedQuality: firstRow.downloadedQuality,
          ),
        ], quality: '320'),
      );

      expect(requestedQualities, ['128', '320']);
      final jobs = manager
          .snapshot()
          .where((job) => job.uuidId == 'abc')
          .toList(growable: false);
      expect(jobs, hasLength(1));
      expect(jobs.single.isCompleted, isTrue);

      final secondRow = await (db.select(
        db.tracks,
      )..where((t) => t.uuidId.equals('abc'))).getSingle();
      expect(secondRow.downloadedQuality, '320');
    },
  );

  test(
    'enqueueTracksAtQuality replacement: success swaps DB and removes old file',
    () async {
      // Two-phase contract on the happy path. The replacement must write to a
      // distinct file, swap the DB to point at it, and only then remove the
      // old copy.
      final existingPath = p.join(tempDir.path, 'tracks', 'abc.mp3');
      await Directory(p.dirname(existingPath)).create(recursive: true);
      await File(existingPath).writeAsBytes([9, 9, 9, 9]);
      await _insertTrack(
        db,
        'abc',
        filePath: existingPath,
        downloadedBitrateKbps: 128,
        downloadedQuality: '128',
      );

      final manager = buildManager(
        client: MockClient(
          (_) async => http.Response.bytes(
            [1, 2, 3, 4, 5],
            200,
            headers: {
              'x-audio-bitrate-kbps': '320',
              'x-audio-extension': 'mp3',
            },
          ),
        ),
      );
      addTearDown(manager.dispose);

      await _finished(
        manager,
        ['abc'],
        trigger: () => manager.enqueueTracksAtQuality([
          _track(
            'abc',
            filePath: existingPath,
            downloadedBitrateKbps: 128,
            downloadedQuality: '128',
          ),
        ], quality: '320'),
      );

      final row = await (db.select(
        db.tracks,
      )..where((t) => t.uuidId.equals('abc'))).getSingle();
      expect(row.filePath, isNotNull);
      expect(row.filePath, isNot(p.basename(existingPath)));
      expect(disk(tempDir, row.filePath!).existsSync(), isTrue);
      expect(await disk(tempDir, row.filePath!).readAsBytes(), [1, 2, 3, 4, 5]);
      expect(row.downloadedBitrateKbps, 320);
      expect(row.downloadedQuality, '320');
      expect(File(existingPath).existsSync(), isFalse);
      // No partial leaks.
      final leftoverPartials = Directory(p.join(tempDir.path, 'tracks'))
          .listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith('.partial'))
          .toList();
      expect(leftoverPartials, isEmpty);
    },
  );

  // A download without a stored quality has no bitrate fallback; it is never
  // "already at this quality".
  test('enqueueTracksAtQuality: a copy without a stored quality is replaced '
      'even when its bitrate matches', () async {
    final existingPath = p.join(tempDir.path, 'tracks', 'abc.mp3');
    await Directory(p.dirname(existingPath)).create(recursive: true);
    await File(existingPath).writeAsBytes([9]);
    await _insertTrack(
      db,
      'abc',
      filePath: existingPath,
      downloadedBitrateKbps: 320,
    );
    final manager = buildManager(
      client: MockClient((_) async => http.Response('', 500)),
      isOfflineFn: () => true, // the job stays queued
    );
    addTearDown(manager.dispose);

    await manager.enqueueTracksAtQuality([
      _track('abc', filePath: existingPath, downloadedBitrateKbps: 320),
    ], quality: '320');

    final job = manager.snapshot().single;
    expect(job.uuidId, 'abc');
    expect(job.replacesFilePath, existingPath);
  });

  test(
    'enqueueTracksAtQuality replacement: failure preserves old file and DB row',
    () async {
      // Replacement download returns 500. The user's working copy and the DB
      // row pointing at it must survive untouched, and no temp file may leak.
      final existingPath = p.join(tempDir.path, 'tracks', 'abc.mp3');
      await Directory(p.dirname(existingPath)).create(recursive: true);
      await File(existingPath).writeAsBytes([9, 9, 9, 9]);
      await _insertTrack(
        db,
        'abc',
        filePath: existingPath,
        downloadedBitrateKbps: 128,
        downloadedQuality: '128',
      );

      final manager = buildManager(
        client: MockClient((_) async => http.Response('boom', 500)),
      );
      addTearDown(manager.dispose);

      await _finished(
        manager,
        ['abc'],
        trigger: () => manager.enqueueTracksAtQuality([
          _track(
            'abc',
            filePath: existingPath,
            downloadedBitrateKbps: 128,
            downloadedQuality: '128',
          ),
        ], quality: '320'),
      );

      // The job ends in failed but the user's working copy is untouched.
      expect(manager.snapshot().single.isFailed, isTrue);
      expect(File(existingPath).existsSync(), isTrue);
      expect(await File(existingPath).readAsBytes(), [9, 9, 9, 9]);
      final row = await (db.select(
        db.tracks,
      )..where((t) => t.uuidId.equals('abc'))).getSingle();
      expect(row.filePath, existingPath);
      expect(row.downloadedBitrateKbps, 128);
      expect(row.downloadedQuality, '128');

      // No replacement file or partial left behind. The only file in the
      // tracks dir should be the original.
      final tracksDir = Directory(p.join(tempDir.path, 'tracks'));
      final files = tracksDir
          .listSync()
          .whereType<File>()
          .map((f) => f.path)
          .toList();
      expect(files, [existingPath]);
    },
  );

  test('enqueueTracksAtQuality replacement: a failure before the rename '
      'preserves the old file and DB row', () async {
    // The pre-rename hook throws: the downloader treats this as an error
    // path, cleans up the partial, and never touches the destination or
    // the DB row.
    final existingPath = p.join(tempDir.path, 'old-working-copy.mp3');
    await File(existingPath).writeAsBytes([9, 9, 9, 9]);
    await _insertTrack(
      db,
      'abc',
      filePath: existingPath,
      downloadedBitrateKbps: 128,
      downloadedQuality: '128',
    );

    final manager = buildManager(
      client: MockClient(
        (_) async => http.Response.bytes(
          [1, 2, 3],
          200,
          headers: {'x-audio-extension': 'mp3'},
        ),
      ),
    );
    addTearDown(manager.dispose);

    // Throwing from the pre-rename hook is the cleanest deterministic way
    // to abort the worker post-stream / pre-rename without involving the
    // reset path (which would intentionally wipe known files).
    manager.testHookBeforeRename = (_) async {
      throw const FormatException('simulated mid-commit cancellation');
    };

    await _finished(
      manager,
      ['abc'],
      trigger: () => manager.enqueueTracksAtQuality([
        _track(
          'abc',
          filePath: existingPath,
          downloadedBitrateKbps: 128,
          downloadedQuality: '128',
        ),
      ], quality: '320'),
    );

    // The worker bailed before the swap. The user's working copy survives,
    // and the DB row still points at it at the original quality.
    expect(File(existingPath).existsSync(), isTrue);
    expect(await File(existingPath).readAsBytes(), [9, 9, 9, 9]);
    final row = await (db.select(
      db.tracks,
    )..where((t) => t.uuidId.equals('abc'))).getSingle();
    expect(row.filePath, existingPath);
    expect(row.downloadedBitrateKbps, 128);
    expect(row.downloadedQuality, '128');
  });

  test('recovers from a transient 503 on the audio stream', () async {
    await _insertTrack(db, 'abc');
    var calls = 0;
    final paths = <String>[];
    final manager = buildManager(
      client: MockClient((req) async {
        calls++;
        paths.add(req.url.path);
        if (calls == 1) return http.Response('try again', 503);
        return http.Response.bytes(
          [1, 2, 3, 4],
          200,
          headers: {'x-audio-bitrate-kbps': '320'},
        );
      }),
    );
    addTearDown(manager.dispose);

    await _finished(manager, [
      'abc',
    ], trigger: () => manager.enqueueTracks([_track('abc')], quality: '320'));

    expect(
      calls,
      2,
      reason: 'request factory must be invoked once per attempt',
    );
    expect(paths, everyElement('/tracks/abc/stream'));
    final job = manager.snapshot().first;
    expect(job.isCompleted, isTrue);

    final row = await (db.select(
      db.tracks,
    )..where((t) => t.uuidId.equals('abc'))).getSingle();
    expect(row.filePath, isNotNull);
    expect(disk(tempDir, row.filePath!).existsSync(), isTrue);
    expect(await disk(tempDir, row.filePath!).readAsBytes(), [1, 2, 3, 4]);
  });

  test('cover-art FS failure does not fail the audio job', () async {
    const coverArtId = 555;
    await _insertTrack(db, 'abc', coverArtId: coverArtId, hasAlbumArt: true);

    // Pre-create a non-empty directory where the cover art file would land
    // so the LocalCoverArtStore's rename throws FileSystemException.
    final blockingDir = Directory(
      p.join(coverStore.directory.path, '$coverArtId.bin'),
    );
    await blockingDir.create(recursive: true);
    await File(p.join(blockingDir.path, 'inside')).writeAsBytes([0]);

    final manager = buildManager(
      client: MockClient((req) async {
        if (req.url.path == '/tracks/abc/stream') {
          return http.Response.bytes(
            [1, 2, 3, 4],
            200,
            headers: {'x-audio-bitrate-kbps': '320'},
          );
        }
        if (req.url.path == '/cover_art/$coverArtId') {
          return http.Response.bytes([9, 9, 9], 200);
        }
        return http.Response('unexpected ${req.url.path}', 404);
      }),
    );
    addTearDown(manager.dispose);

    await _finished(manager, [
      'abc',
    ], trigger: () => manager.enqueueTracks([_track('abc')], quality: '320'));

    final job = manager.snapshot().first;
    expect(
      job.isCompleted,
      isTrue,
      reason: 'cover-art FS failure must not fail the audio job',
    );

    final row = await (db.select(
      db.tracks,
    )..where((t) => t.uuidId.equals('abc'))).getSingle();
    expect(row.filePath, isNotNull);
    expect(disk(tempDir, row.filePath!).existsSync(), isTrue);
  });

  test(
    'failed downloads surface as failed jobs and leave file_path null',
    () async {
      await _insertTrack(db, 'abc');
      final manager = buildManager(
        client: MockClient((_) async => http.Response('boom', 500)),
      );
      addTearDown(manager.dispose);

      await _finished(manager, [
        'abc',
      ], trigger: () => manager.enqueueTracks([_track('abc')], quality: '320'));

      final job = manager.snapshot().first;
      expect(job.isFailed, isTrue);

      final row = await (db.select(
        db.tracks,
      )..where((t) => t.uuidId.equals('abc'))).getSingle();
      expect(row.filePath, isNull);
    },
  );

  test(
    'a mid-stream network failure re-queues the job and reports offline',
    () async {
      await _insertTrack(db, 'abc');
      var offline = false;
      final body = scriptedBody();
      addTearDown(() => unawaited(body.close()));
      final manager = buildManager(
        client: MockClient.streaming(
          (req, _) async =>
              http.StreamedResponse(body.stream, 200, contentLength: 999),
        ),
        // Once offline is reported the pump pauses, so the re-queued job stays
        // queued instead of being retried into a tight loop.
        isOfflineFn: () => offline,
        onNetworkFailure: () => offline = true,
      );
      addTearDown(manager.dispose);

      await _jobState(
        manager,
        'abc',
        (j) => j.isActive,
        trigger: () => manager.enqueueTracks([_track('abc')], quality: '320'),
      );
      await _jobState(
        manager,
        'abc',
        (j) => j.isQueued,
        trigger: () {
          body.add(const [1, 2, 3]);
          body.addError(const SocketException('connection reset'));
        },
      );

      expect(offline, isTrue);
      final job = manager.snapshot().first;
      expect(job.isQueued, isTrue);
    },
  );

  test(
    'a mid-stream bare OSError is classified as a network failure too',
    () async {
      await _insertTrack(db, 'abc');
      var offline = false;
      final body = scriptedBody();
      addTearDown(() => unawaited(body.close()));
      final manager = buildManager(
        client: MockClient.streaming(
          (req, _) async =>
              http.StreamedResponse(body.stream, 200, contentLength: 999),
        ),
        isOfflineFn: () => offline,
        onNetworkFailure: () => offline = true,
      );
      addTearDown(manager.dispose);

      await _jobState(
        manager,
        'abc',
        (j) => j.isActive,
        trigger: () => manager.enqueueTracks([_track('abc')], quality: '320'),
      );
      await _jobState(
        manager,
        'abc',
        (j) => j.isQueued,
        trigger: () {
          body.add(const [1, 2, 3]);
          body.addError(const OSError('Connection reset by peer', 54));
        },
      );

      expect(offline, isTrue);
      expect(manager.snapshot().first.isQueued, isTrue);
    },
  );

  test('dispose cancels an active worker before it can commit', () async {
    await _insertTrack(db, 'abc');
    final order = <String>[];
    final listened = Completer<void>();
    final stream = scriptedBody(onListen: listened.complete);
    final (:manager, :downloader) = buildJoined(
      client: _StreamingClient(stream.stream),
      order: order,
    );
    addTearDown(manager.dispose);

    // Reached only by a worker that goes on to commit.
    var reachedCommit = false;
    manager.testHookBeforeRename = (_) async => reachedCommit = true;
    final fileWrites = await _countFilePathWrites(db);

    // The worker's partial file, made real, with the sink it writes through.
    final sinks = <IOSink>[];
    final outer = Zone.current;
    await IOOverrides.runZoned(
      () async {
        await manager.enqueueTracks([_track('abc')], quality: '320');
        await listened.future;
        // One byte of the ten: the worker is writing its partial file.
        await _jobState(manager, 'abc', (j) {
          final s = j.status;
          return s is Active && s.progress > 0;
        }, trigger: () => stream.add([1]));
      },
      createFile: (path) {
        final real = outer.run(() => File(path));
        return path.endsWith('.partial')
            ? _SinkRecordingFile(real, sinks)
            : real;
      },
    );
    expect(sinks, hasLength(1), reason: 'one partial file was opened');
    await sinks.single.flush();
    Iterable<File> partials() {
      final dir = Directory(p.join(tempDir.path, 'tracks'));
      if (!dir.existsSync()) return const [];
      return dir.listSync().whereType<File>().where(
        (f) => f.path.endsWith('.partial'),
      );
    }

    expect(partials(), hasLength(1), reason: 'the partial file is real');

    manager.dispose();
    // The rest of the body (contentLength 10): a worker that was not
    // cancelled would commit it.
    if (stream.hasListener) {
      stream.add(List.filled(9, 1));
      await stream.close();
    }
    // The worker's own end: its partial file is deleted (cancelled) or
    // renamed (committing, after the hook below has been reached).
    await downloader.returned;
    expect(partials(), isEmpty);

    expect(reachedCommit, isFalse, reason: 'the worker did not commit');
    expect(await fileWrites(), 0);
    final row = await (db.select(
      db.tracks,
    )..where((t) => t.uuidId.equals('abc'))).getSingle();
    expect(row.filePath, isNull);
  });

  test('a non-network mid-stream failure fails the job', () async {
    await _insertTrack(db, 'abc');
    var networkReported = false;
    final body = scriptedBody()
      ..add(const [1, 2, 3])
      ..addError(const FormatException('corrupt payload'));
    addTearDown(() => unawaited(body.close()));
    final manager = buildManager(
      client: MockClient.streaming(
        (req, _) async =>
            http.StreamedResponse(body.stream, 200, contentLength: 999),
      ),
      onNetworkFailure: () => networkReported = true,
    );
    addTearDown(manager.dispose);

    await _finished(manager, [
      'abc',
    ], trigger: () => manager.enqueueTracks([_track('abc')], quality: '320'));

    expect(networkReported, isFalse);
    expect(manager.snapshot().first.isFailed, isTrue);
  });

  test('queued jobs wait while offline and resume on recovery', () async {
    await _insertTrack(db, 'abc');
    var offline = true;
    final manager = buildManager(
      client: MockClient((_) async => http.Response.bytes([1, 2, 3], 200)),
      isOfflineFn: () => offline,
    );
    addTearDown(manager.dispose);

    await manager.enqueueTracks([_track('abc')], quality: '320');
    // enqueueTracks schedules (WorkerPool.pump, synchronous) before it
    // returns: a job started while offline would be active already.
    expect(manager.snapshot().first.isQueued, isTrue);
    // Nor does one start a little later (a deferred schedule).
    await pumpEventQueue();
    expect(manager.snapshot().first.isQueued, isTrue);

    offline = false;
    await _finished(manager, ['abc'], trigger: manager.resumeIfPaused);
    expect(manager.snapshot().first.isCompleted, isTrue);
  });

  test('cancelQueued removes a queued job before it runs', () async {
    final gate = Completer<void>();
    final manager = buildManager(
      client: MockClient.streaming((req, _) async {
        await gate.future;
        return http.StreamedResponse(Stream<List<int>>.empty(), 500);
      }),
    );
    // Drain the workers cleanly so notifyListeners isn't called post-dispose.
    addTearDown(() async {
      if (!gate.isCompleted) gate.complete();
      await _idle(manager);
      manager.dispose();
    });

    // Insert 6 tracks; 4 will be active, 2 queued.
    for (var i = 0; i < 6; i++) {
      await _insertTrack(db, 't$i');
    }
    final tracks = [for (var i = 0; i < 6; i++) _track('t$i')];
    await manager.enqueueTracks(tracks, quality: '320');

    manager.cancelQueued('t5');
    expect(manager.snapshot().any((j) => j.uuidId == 't5'), isFalse);
  });

  test(
    'cancelQueued is a no-op for an already-active or unknown uuid',
    () async {
      final body = scriptedBody();
      final manager = buildManager(client: _StreamingClient(body.stream));
      addTearDown(manager.dispose);

      await _insertTrack(db, 'abc');
      // Held active until the active case is checked.
      await _jobState(
        manager,
        'abc',
        (j) => j.isActive,
        trigger: () => manager.enqueueTracks([_track('abc')], quality: '320'),
      );
      manager.cancelQueued('abc');
      expect(
        manager.snapshot().single.isActive,
        isTrue,
        reason: 'an active download is not a queued one',
      );
      await _finished(
        manager,
        ['abc'],
        trigger: () {
          body.add(List.filled(10, 1));
          unawaited(body.close());
        },
      );

      // No throw on unknown id, no change to the snapshot.
      final before = manager.snapshot().length;
      manager.cancelQueued('unknown');
      manager.cancelQueued('abc');
      expect(manager.snapshot().length, before);
    },
  );

  test('clearFinished drops completed jobs', () async {
    await _insertTrack(db, 'abc');
    final manager = buildManager(
      client: MockClient((_) async => http.Response.bytes([1], 200)),
    );
    addTearDown(manager.dispose);

    await _finished(manager, [
      'abc',
    ], trigger: () => manager.enqueueTracks([_track('abc')], quality: '320'));

    expect(manager.snapshot().where((j) => j.isCompleted), isNotEmpty);

    manager.clearFinished();
    expect(manager.snapshot(), isEmpty);
  });

  test('deleteDownload removes the file and clears file_path', () async {
    // Under the downloads root: only files there are the app's to delete.
    final localPath = p.join(tempDir.path, 'tracks', 'local.audio');
    await File(localPath).create(recursive: true);
    await File(localPath).writeAsBytes([1, 2, 3]);
    await _insertTrack(db, 'abc', filePath: localPath);

    final manager = buildManager(
      client: MockClient((_) async => http.Response('', 404)),
    );
    addTearDown(manager.dispose);

    await manager.deleteDownload('abc');

    expect(File(localPath).existsSync(), isFalse);
    final row = await (db.select(
      db.tracks,
    )..where((t) => t.uuidId.equals('abc'))).getSingle();
    expect(row.filePath, isNull);
  });

  // Delete on a damaged download removes the kept file too.
  for (final bulk in [false, true]) {
    test('${bulk ? 'deleteDownloadsForUuids' : 'deleteDownload'} removes a '
        'damaged file and clears the mark', () async {
      final damaged = p.join(tempDir.path, 'tracks', 'damaged.audio');
      await File(damaged).create(recursive: true);
      await File(damaged).writeAsBytes([9]);
      await _insertTrack(db, 'abc');
      await (db.update(db.tracks)..where((t) => t.uuidId.equals('abc'))).write(
        TracksCompanion(damagedFilePath: Value(damaged)),
      );
      final manager = buildManager(
        client: MockClient((_) async => http.Response('', 404)),
      );
      addTearDown(manager.dispose);
      if (bulk) {
        await manager.deleteDownloadsForUuids(['abc']);
      } else {
        await manager.deleteDownload('abc');
      }
      expect(File(damaged).existsSync(), isFalse);
      final row = await (db.select(
        db.tracks,
      )..where((t) => t.uuidId.equals('abc'))).getSingle();
      expect((row.filePath, row.damagedFilePath), (null, null));
    });
  }

  test('deleteDownload tolerates a missing file on disk', () async {
    final missingPath = p.join(tempDir.path, 'missing.audio');
    await _insertTrack(db, 'abc', filePath: missingPath);

    final manager = buildManager(
      client: MockClient((_) async => http.Response('', 404)),
    );
    addTearDown(manager.dispose);

    await manager.deleteDownload('abc');

    final row = await (db.select(
      db.tracks,
    )..where((t) => t.uuidId.equals('abc'))).getSingle();
    expect(row.filePath, isNull);
  });

  test('deleteDownload removes a queued job before it can start', () async {
    // Saturate the worker pool with gated downloads so the 5th uuid sits
    // queued. Deleting that uuid must drop the job from the queue and
    // leave the DB row clean — no late commit can sneak in because the
    // worker never ran.
    final gate = Completer<void>();
    final manager = buildManager(
      client: MockClient.streaming((req, _) async {
        await gate.future;
        return http.StreamedResponse(Stream<List<int>>.empty(), 500);
      }),
    );
    addTearDown(() async {
      if (!gate.isCompleted) gate.complete();
      await _idle(manager);
      manager.dispose();
    });

    for (var i = 0; i < 5; i++) {
      await _insertTrack(db, 'q$i');
    }
    final tracks = [for (var i = 0; i < 5; i++) _track('q$i')];
    // 4 workers busy; q4 should be the queued one.
    await _jobState(
      manager,
      'q4',
      (_) => true,
      trigger: () => manager.enqueueTracks(tracks, quality: '320'),
    );
    final queued = manager.snapshot().firstWhere((j) => j.uuidId == 'q4');
    expect(queued.isQueued, isTrue);

    await manager.deleteDownload('q4');

    expect(manager.snapshot().any((j) => j.uuidId == 'q4'), isFalse);
    final row = await (db.select(
      db.tracks,
    )..where((t) => t.uuidId.equals('q4'))).getSingle();
    expect(row.filePath, isNull);
  });

  test('deleteDownload fences an active worker before rename', () async {
    // Active worker is parked just before the partial→destination rename.
    // The fence must cause the commit to abort, no destination file is
    // written, and the DB row stays cleared.
    await _insertTrack(db, 'abc');
    final manager = buildManager(
      client: MockClient((_) async => http.Response.bytes([1, 2, 3], 200)),
    );
    addTearDown(manager.dispose);

    final hookEntered = Completer<void>();
    final releaseHook = Completer<void>();
    manager.testHookBeforeRename = (_) async {
      if (!hookEntered.isCompleted) hookEntered.complete();
      await releaseHook.future;
    };
    // Reached only after the partial was renamed into place.
    var renamed = false;
    manager.testHookBeforeDbWrite = (_) async => renamed = true;

    await manager.enqueueTracks([_track('abc')], quality: '320');
    await hookEntered.future;

    // Kick off delete; it must await the fenced worker. deleteDownload
    // sets the fence before its call returns (the first statement of
    // WorkerPool.fenceUuid, reached with no suspension), so the hook is
    // released at once: no wait, and no order left to timing.
    final deleteFuture = manager.deleteDownload('abc');
    releaseHook.complete();
    await deleteFuture;

    expect(renamed, isFalse, reason: 'the rename was refused');
    final row = await (db.select(
      db.tracks,
    )..where((t) => t.uuidId.equals('abc'))).getSingle();
    expect(row.filePath, isNull);
    // The worker should have cleaned its partial on the cancellation path,
    // and the rename never executed — the tracks dir should be empty of
    // committed files.
    final tracksDir = Directory(p.join(tempDir.path, 'tracks'));
    if (tracksDir.existsSync()) {
      final leftover = tracksDir
          .listSync()
          .whereType<File>()
          .where((f) => !f.path.endsWith('.partial'))
          .toList();
      expect(leftover, isEmpty);
    }
  });

  test(
    'deleteDownload fences an active worker between rename and DB write',
    () async {
      // Worker has renamed the partial into place but hasn't written the DB
      // row yet. The fence has to delete that orphan destination file too —
      // deleteDownload's later DB read won't see a file_path to follow.
      await _insertTrack(db, 'abc');
      final manager = buildManager(
        client: MockClient((_) async => http.Response.bytes([1, 2, 3], 200)),
      );
      addTearDown(manager.dispose);

      final hookEntered = Completer<void>();
      final releaseHook = Completer<void>();
      manager.testHookBeforeDbWrite = (_) async {
        if (!hookEntered.isCompleted) hookEntered.complete();
        await releaseHook.future;
      };

      await manager.enqueueTracks([_track('abc')], quality: '320');
      await hookEntered.future;

      final tracksDir = Directory(p.join(tempDir.path, 'tracks'));
      final renamed = tracksDir
          .listSync()
          .whereType<File>()
          .where((f) => !f.path.endsWith('.partial'))
          .toList();
      expect(renamed, hasLength(1));
      final destinationPath = renamed.first.path;
      final fileWrites = await _countFilePathWrites(db);

      // deleteDownload sets the fence before its call returns, so the hook
      // is released at once (no wait).
      final deleteFuture = manager.deleteDownload('abc');
      releaseHook.complete();
      // The fence waits for the worker.
      await deleteFuture;

      // The downloader's between-rename-and-DB-write fence check must have
      // cleaned this up; deleteDownload couldn't have seen the path because
      // no DB row referenced it. Nor was the file ever recorded (a later
      // clean-up would hide a row written late).
      expect(await fileWrites(), 0, reason: 'the DB write was refused');
      expect(File(destinationPath).existsSync(), isFalse);
      final row = await (db.select(
        db.tracks,
      )..where((t) => t.uuidId.equals('abc'))).getSingle();
      expect(row.filePath, isNull);
    },
  );

  test('successful downloads bump downloadStatusVersion', () async {
    await _insertTrack(db, 'abc');
    final manager = buildManager(
      client: MockClient((_) async => http.Response.bytes([1], 200)),
    );
    addTearDown(manager.dispose);

    final before = manager.downloadStatusVersion.value;
    await _finished(manager, [
      'abc',
    ], trigger: () => manager.enqueueTracks([_track('abc')], quality: '320'));

    expect(manager.downloadStatusVersion.value, greaterThan(before));
  });

  test('deleteDownload bumps downloadStatusVersion', () async {
    final path = p.join(tempDir.path, 'foo.audio');
    await File(path).writeAsBytes([1]);
    await _insertTrack(db, 'abc', filePath: path);

    final manager = buildManager(
      client: MockClient((_) async => http.Response('', 404)),
    );
    addTearDown(manager.dispose);

    final before = manager.downloadStatusVersion.value;
    await manager.deleteDownload('abc');
    expect(manager.downloadStatusVersion.value, greaterThan(before));
  });

  test(
    'enqueueTracks calls scheduleWarmUuids when warmService is provided',
    () async {
      final capturedUuids = <List<String>>[];
      final capturedQualities = <String>[];
      final fakeWarm = _RecordingWarmService(
        onWarmUuids: (uuids, quality) {
          capturedUuids.add(uuids);
          capturedQualities.add(quality);
        },
      );

      transport.inner = MockClient(
        (_) async => http.Response.bytes(
          [1, 2, 3],
          200,
          headers: {
            'content-type': 'audio/mp4',
            'x-audio-extension': 'm4a',
            'x-audio-bitrate-kbps': '128',
          },
        ),
      );
      final manager = DownloadManager(
        apiClient: api,
        db: db,
        coverArtStore: coverStore,
        directoryProvider: () async => tempDir,
        warmService: fakeWarm,
        streamQualityFn: () => '256',
        isOfflineFn: () => true, // the jobs stay queued
      );
      addTearDown(manager.dispose);

      final tracks = [_track('uuid-1'), _track('uuid-2')];
      await manager.enqueueTracks(tracks, quality: '128');
      expect(manager.snapshot().map((j) => j.uuidId), ['uuid-1', 'uuid-2']);

      // scheduleWarmUuids should have been called once with both UUIDs and the
      // stream quality (not the download quality).
      expect(capturedUuids, hasLength(1));
      expect(capturedUuids.first, containsAll(['uuid-1', 'uuid-2']));
      expect(capturedQualities.first, '256');
    },
  );
}

/// A [QueueWarmService] subclass that records [scheduleWarmUuids] calls.
class _RecordingWarmService extends QueueWarmService {
  final void Function(List<String> uuids, String quality) onWarmUuids;

  _RecordingWarmService({required this.onWarmUuids})
    : super(queueRepo: _NoopQueueRepo(), apiClient: noServerApi());

  @override
  void scheduleWarmUuids(List<String> trackUuids, {required String quality}) {
    onWarmUuids(trackUuids, quality);
  }
}

class _NoopQueueRepo implements QueueRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError(invocation.memberName.toString());
}

extension on TrackUI {
  TrackUI copyWithFilePath(String? filePath) => TrackUI(
    uuidId: uuidId,
    filePath: filePath,
    createdAt: createdAt,
    lastUpdated: lastUpdated,
    title: title,
    artist: artist,
    album: album,
    albumArtist: albumArtist,
    artistId: artistId,
    albumId: albumId,
    year: year,
    date: date,
    genre: genre,
    trackNumber: trackNumber,
    discNumber: discNumber,
    codec: codec,
    duration: duration,
    bitrateKbps: bitrateKbps,
    sampleRateHz: sampleRateHz,
    channels: channels,
    hasAlbumArt: hasAlbumArt,
    coverArtId: coverArtId,
    downloadedBitrateKbps: downloadedBitrateKbps,
    downloadedQuality: downloadedQuality,
  );
}
