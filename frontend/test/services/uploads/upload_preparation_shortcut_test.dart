// The shortcut of the preparation: a file that a local intent of this binding
// already describes (same path, length and modification time, digest stored) is
// not read again, while the server is still asked, one call per 200 files.
import 'dart:io';

import 'package:drift/drift.dart' show Value, Variable;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart' hide UploadRun;
import 'package:frontend/models/dto/known_files_dtos.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/clock.dart';
import 'package:frontend/services/operations/durable_submission.dart';
import 'package:frontend/services/uploads/upload_digest_cache.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_preparation.dart';
import 'package:frontend/services/uploads/upload_run_store.dart';
import 'package:frontend/services/uploads/upload_source.dart';

import '../../helpers/fake_clock.dart';
import '../../helpers/fake_uploads_api.dart';
import '../../helpers/server_binding.dart';
import '../../helpers/test_database.dart';

/// A file source that records every read of its content.
class _CountingSource extends FileUploadSource {
  _CountingSource(FileUploadSource from, this.reads)
    : super(
        path: from.path,
        displayName: from.displayName,
        length: from.length,
        mtimeMs: from.mtimeMs,
      );
  final List<String> reads;

  @override
  Stream<List<int>> openRead() {
    reads.add(path);
    return super.openRead();
  }
}

/// A digest cache whose writes fail.
class _FailingDigestCache extends UploadDigestCacheStore {
  _FailingDigestCache(
    AppDatabase db,
    ServerBindingRepository binding,
    Clock clock,
  ) : super(db: db, binding: binding, clock: clock);

  @override
  Future<void> remember(
    String bindingToken, {
    required String sourcePath,
    required int length,
    required int mtimeMs,
    required String sha256,
  }) async => throw StateError('disk full');
}

void main() {
  late Directory dir;
  late AppDatabase db;
  late ServerBindingRepository binding;
  late FakeClock clock;
  late String token;
  late UploadRunStore runs;
  late UploadIntentStore store;
  late FakeKnownFiles known;
  late List<String> reads;
  late UploadDigestCacheStore cache;

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('upload_shortcut_test');
    db = testDatabase();
    binding = ServerBindingRepository(db);
    clock = FakeClock(startUtcMs: 5000);
    token = await seedTestBinding(db, reconciled: true);
    runs = UploadRunStore(db: db, binding: binding, clock: clock);
    store = UploadIntentStore(db: db, binding: binding, clock: clock);
    known = FakeKnownFiles(answer: (_) async => {});
    cache = UploadDigestCacheStore(db: db, binding: binding, clock: clock);
    reads = [];
  });
  tearDown(() async {
    dir.deleteSync(recursive: true);
  });

  IntentPreparationShortcut shortcut({
    String? bindingToken,
    UploadDigestCacheStore? digestCache,
  }) => IntentPreparationShortcut(
    intents: store,
    bindingToken: () async => bindingToken ?? token,
    digestCache: digestCache,
  );

  IntentReattachLookup reattachLookup() =>
      IntentReattachLookup(intents: store, bindingToken: () async => token);

  var uuids = 0;
  var passesRequested = 0;
  UploadPreparation build(
    PreparationShortcut shortcut, {
    ReattachLookup reattach = noReattach,
    UploadDigestCacheStore? digestCache,
  }) => UploadPreparation(
    shortcut: shortcut,
    digestCache: digestCache,
    known: known,
    reattach: reattach,
    askAgain: Future<void>.value,
    bindingToken: token,
    limits: const UploadLimits(),
    intents: store,
    runs: runs,
    submissions: DurableSubmission(db: db, binding: binding, clock: clock),
    clock: clock,
    onBatchStored: () => passesRequested++,
    newUuid: () => 'u-${(++uuids).toString().padLeft(6, '0')}',
  );

  Future<FileUploadSource> open(String name, String content) async {
    final f = File('${dir.path}/$name')..writeAsStringSync(content);
    return FileUploadSource.open(f.path);
  }

  Future<UploadRun> newRun(int files) => runs.create(
    token,
    kind: 'folder',
    label: 'Music',
    autoImport: false,
    filesFound: files,
  );

  Future<String> runOver(List<FileUploadSource> sources) async {
    final run = await newRun(sources.length);
    await build(
      shortcut(),
    ).run(run, [for (final s in sources) _CountingSource(s, reads)]);
    return run.runId;
  }

  List<int> lengths() => [for (final c in known.calls) c.length];

  Future<int> intentCount() async =>
      (await db
              .customSelect('SELECT COUNT(*) AS n FROM upload_intents')
              .getSingle())
          .read<int>('n');

  test('a second run over the same folder reads no file and still asks the '
      'server once per 200 files', () async {
    final sources = [
      for (var i = 0; i < 401; i++) await open('f$i.flac', 'content-$i'),
    ];
    await runOver(sources);
    expect(reads, hasLength(401));
    expect(lengths(), [200, 200, 1]);

    reads.clear();
    known.calls.clear();
    final secondId = await runOver(sources);

    expect(reads, isEmpty);
    expect(lengths(), [200, 200, 1]);
    final second = await runs.find(token, secondId);
    expect(second!.filesPrepared, 401);
  });

  test('a file whose length or modification time differs is read', () async {
    final a = await open('a.flac', 'abc');
    final b = await open('b.flac', 'abcd');
    final c = await open('c.flac', 'abcde');
    await runOver([a, b, c]);
    reads.clear();

    // a: another length, the old modification time. b: the same length,
    // another modification time. c: unchanged.
    File(a.path).writeAsStringSync('abcdef');
    File(
      a.path,
    ).setLastModifiedSync(DateTime.fromMillisecondsSinceEpoch(a.mtimeMs!));
    File(b.path).setLastModifiedSync(
      DateTime.fromMillisecondsSinceEpoch(b.mtimeMs! + 5000),
    );
    await runOver([
      await FileUploadSource.open(a.path),
      await FileUploadSource.open(b.path),
      await FileUploadSource.open(c.path),
    ]);

    expect(reads, unorderedEquals([a.path, b.path]));
  });

  test('an intent whose modification time is unknown is not used', () async {
    final a = await open('a.flac', 'abc');
    await runOver([a]);
    await db.customStatement(
      'UPDATE upload_intents SET source_mtime_ms = NULL',
    );
    reads.clear();

    await runOver([a]);

    expect(reads, [a.path]);
    // Two unknown modification times are not a match either.
    expect(await shortcut().lookup(a.path, a.length, null), isNull);
  });

  test('an intent of another binding is not used', () async {
    final a = await open('a.flac', 'abc');
    await runOver([a]);
    reads.clear();

    expect(
      await shortcut(
        bindingToken: 'another-binding',
      ).lookup(a.path, a.length, a.mtimeMs),
      isNull,
    );
    expect(await shortcut().lookup(a.path, a.length, a.mtimeMs), isNotNull);
    expect(
      await IntentPreparationShortcut(
        intents: store,
        bindingToken: () async => null,
      ).lookup(a.path, a.length, a.mtimeMs),
      isNull,
    );
  });

  test('a shortcut file whose digest the run already holds counts as '
      'repeated', () async {
    final a = await open('a.flac', 'abc');
    final copy = await open('copy.flac', 'abc');
    await runOver([a]);
    await runOver([copy]);
    expect(await intentCount(), 2);
    reads.clear();

    final thirdId = await runOver([a, copy]);

    expect(reads, isEmpty);
    // One of the two is queued again, the other is a repeat.
    expect(await intentCount(), 3);
    final third = await runs.find(token, thirdId);
    expect(third!.leftOut, 1);
    expect(third.filesPrepared, 2);
  });

  group('remembered digests', () {
    Map<({String sha256, int length}), KnownFile> inLibrary(
      List<({String sha256, int length})> files,
    ) => knownAs({for (final f in files) f: KnownFileStatus.inLibrary});

    Future<void> runWith(
      List<FileUploadSource> sources, {
      bool resumed = false,
      UploadRun? run,
      UploadDigestCacheStore? digestCache,
    }) async =>
        build(shortcut(digestCache: digestCache), digestCache: digestCache).run(
          run ?? await newRun(sources.length),
          [for (final s in sources) _CountingSource(s, reads)],
          resumed: resumed,
        );

    Future<List<Map<String, Object?>>> cacheRows() async => [
      for (final r
          in await db
              .customSelect(
                'SELECT source_path, byte_length, mtime_ms '
                'FROM upload_digest_cache '
                'ORDER BY source_path',
              )
              .get())
        r.data,
    ];

    test('a file the server already has is not read again by a resumed run, '
        'nor by a later one', () async {
      known = FakeKnownFiles(answer: (files) async => inLibrary(files));
      final sources = [
        await open('a.flac', 'abc'),
        await open('b.flac', 'abcd'),
        await open('c.flac', 'abcde'),
      ];
      final run = await newRun(3);
      await runWith(sources, run: run, digestCache: cache);
      expect(reads, hasLength(3));
      expect(await intentCount(), 0);

      reads.clear();
      known.calls.clear();
      await runWith(sources, run: run, resumed: true, digestCache: cache);
      expect(reads, isEmpty);
      expect(lengths(), [3]);

      known.calls.clear();
      await runWith(sources, digestCache: cache);
      expect(reads, isEmpty);
      expect(lengths(), [3]);
    });

    test('a file whose length or modification time changed since its hash is '
        'read again, and its digest replaced', () async {
      known = FakeKnownFiles(answer: (files) async => inLibrary(files));
      final a = await open('a.flac', 'abc');
      final b = await open('b.flac', 'abcd');
      final c = await open('c.flac', 'abcde');
      await runWith([a, b, c], digestCache: cache);
      reads.clear();

      File(a.path).writeAsStringSync('abcdef');
      File(
        a.path,
      ).setLastModifiedSync(DateTime.fromMillisecondsSinceEpoch(a.mtimeMs!));
      File(b.path).setLastModifiedSync(
        DateTime.fromMillisecondsSinceEpoch(b.mtimeMs! + 5000),
      );
      final a2 = await FileUploadSource.open(a.path);
      final b2 = await FileUploadSource.open(b.path);
      final c2 = await FileUploadSource.open(c.path);
      await runWith([a2, b2, c2], digestCache: cache);

      expect(reads, unorderedEquals([a.path, b.path]));
      expect(await cacheRows(), [
        {
          'source_path': a.path,
          'byte_length': a2.length,
          'mtime_ms': a2.mtimeMs,
        },
        {
          'source_path': b.path,
          'byte_length': b2.length,
          'mtime_ms': b2.mtimeMs,
        },
        {
          'source_path': c.path,
          'byte_length': c2.length,
          'mtime_ms': c2.mtimeMs,
        },
      ]);
    });

    test(
      'a file with an unknown modification time is remembered nowhere',
      () async {
        known = FakeKnownFiles(answer: (files) async => inLibrary(files));
        final from = await open('a.flac', 'abc');
        final unknownTime = FileUploadSource(
          path: from.path,
          displayName: from.displayName,
          length: from.length,
          mtimeMs: null,
        );

        await runWith([unknownTime], digestCache: cache);

        expect(reads, [from.path]);
        expect(await cacheRows(), isEmpty);
      },
    );

    test('a remembered digest of another binding is not used', () async {
      known = FakeKnownFiles(answer: (files) async => inLibrary(files));
      final a = await open('a.flac', 'abc');
      await db.customStatement(
        'INSERT INTO upload_digest_cache (local_binding_id, source_path, '
        'byte_length, mtime_ms, sha256, hashed_at) VALUES (?, ?, ?, ?, ?, ?)',
        ['other-binding', a.path, a.length, a.mtimeMs, 'ab' * 32, 1],
      );

      await runWith([a], digestCache: cache);

      expect(reads, [a.path]);
    });

    test(
      'a digest that cannot be remembered does not stop the preparation',
      () async {
        known = FakeKnownFiles(answer: (files) async => inLibrary(files));
        final a = await open('a.flac', 'abc');
        final run = await newRun(1);

        await runWith(
          [a],
          run: run,
          digestCache: _FailingDigestCache(db, binding, clock),
        );

        expect(lengths(), [1]);
        final stored = await runs.find(token, run.runId);
        expect(stored!.alreadyOnServer, 1);
        expect(stored.filesPrepared, 1);
      },
    );
  });

  group('reattach', () {
    // SHA-256 of "abc".
    const shaAbc =
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad';

    Future<void> put(
      String item, {
      String state = 'allocated',
      int createdAt = 1,
      String? run,
      String? transfer,
      String? code,
    }) => db
        .into(db.uploadIntents)
        .insert(
          UploadIntentsCompanion.insert(
            itemUuid: item,
            batchUuid: 'b-old',
            selectionIndex: 0,
            displayName: '$item.flac',
            lastState: state,
            localBindingId: token,
            createdAt: createdAt,
            updatedAt: createdAt,
            sourcePath: const Value('/old/place/x.flac'),
            sourceMtimeMs: const Value(1),
            expectedSha256: const Value(shaAbc),
            expectedLength: const Value(3),
            runId: Value(run),
            transferOperationUuid: Value(transfer),
            lastErrorCode: Value(code),
          ),
        );

    Future<Map<String, Object?>> row(String item) async =>
        (await db
                .customSelect(
                  'SELECT source_path, source_mtime_ms, last_state, '
                  'last_error_code, '
                  'transfer_operation_uuid FROM upload_intents '
                  'WHERE item_uuid = ?',
                  variables: [Variable.withString(item)],
                )
                .getSingle())
            .data;

    Future<int> allocations() async =>
        (await db
                .customSelect(
                  "SELECT COUNT(*) AS n FROM durable_submissions "
                  "WHERE kind = 'upload_allocation'",
                )
                .getSingle())
            .read<int>('n');

    Future<UploadRun> reattachOver(FileUploadSource file) async {
      passesRequested = 0;
      final run = await newRun(1);
      await build(
        noShortcut,
        reattach: reattachLookup(),
      ).run(run, [_CountingSource(file, reads)]);
      return (await runs.find(token, run.runId))!;
    }

    test('an allocated intent gets the new file as its source; no intent '
        'and no allocation are made', () async {
      final file = await open('new-place.flac', 'abc');
      await put('i-1', transfer: 'old-transfer');

      final run = await reattachOver(file);

      final stored = await row('i-1');
      expect(stored['source_path'], file.path);
      expect(stored['source_mtime_ms'], file.mtimeMs);
      expect(stored['last_state'], 'allocated');
      expect(stored['transfer_operation_uuid'], 'old-transfer');
      expect(await intentCount(), 1);
      expect(await allocations(), 0);
      expect(run.filesPrepared, 1);
      // The row is another upload's (it has no run): the file is sent
      // through that row and counted left out of this one.
      expect(run.leftOut, 1);
      expect(known.calls, isEmpty);
    });

    test('a needs_reselect intent becomes allocated with a new transfer id '
        'and no error code, and a pass is requested', () async {
      final file = await open('new-place.flac', 'abc');
      await put(
        'i-1',
        state: 'needs_reselect',
        transfer: 'old-transfer',
        code: 'source_lost',
      );

      await reattachOver(file);

      final stored = await row('i-1');
      expect(stored['source_path'], file.path);
      expect(stored['last_state'], 'allocated');
      expect(stored['last_error_code'], isNull);
      expect(stored['transfer_operation_uuid'], isNot('old-transfer'));
      expect(stored['transfer_operation_uuid'], isNotNull);
      expect(passesRequested, greaterThan(0));
      expect(await intentCount(), 1);
    });

    test('a transferring intent keeps its state and transfer id', () async {
      final file = await open('new-place.flac', 'abc');
      await put('i-1', state: 'transferring', transfer: 'running-transfer');

      await reattachOver(file);

      final stored = await row('i-1');
      expect(stored['source_path'], file.path);
      expect(stored['last_state'], 'transferring');
      expect(stored['transfer_operation_uuid'], 'running-transfer');
      expect(await intentCount(), 1);
    });

    test('of two waiting intents the newer is taken', () async {
      final file = await open('new-place.flac', 'abc');
      await put('old', createdAt: 1);
      await put('new', createdAt: 7);

      await reattachOver(file);

      expect((await row('new'))['source_path'], file.path);
      expect((await row('old'))['source_path'], '/old/place/x.flac');
    });

    test('an intent of a run waiting for its folder is not answered', () async {
      final file = await open('new-place.flac', 'abc');
      final waiting = await newRun(1);
      await runs.update(token, waiting.runId, state: 'needs_folder');
      await put('i-1', run: waiting.runId);

      await reattachOver(file);

      expect((await row('i-1'))['source_path'], '/old/place/x.flac');
      expect(await intentCount(), 2);
      expect(await allocations(), 1);
    });
  });
}
