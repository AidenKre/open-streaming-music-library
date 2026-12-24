// Preparing a run's files one at a time: each file is hashed, a repeat in the
// run or a file that changed while it was read is left out, the server is asked
// about the rest up to 200 at a time, and the files it does not know are queued
// in batches stored as they fill (intents first, then the frozen allocation, as
// `addFiles` stores them). A call to the server that throws queues none of its
// files: they are asked again first once the wait for the next chance
// completes. The shortcut, reattach and the real server call are fakes here.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/authenticated_client.dart';
import 'package:frontend/database/database.dart' hide UploadRun;
import 'package:frontend/models/dto/known_files_dtos.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/operations/durable_submission.dart';
import 'package:frontend/services/uploads/upload_batch_ids.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:frontend/services/uploads/upload_preparation.dart';
import 'package:frontend/services/uploads/upload_run_store.dart';
import 'package:frontend/services/uploads/upload_source.dart';
import 'package:frontend/services/uploads/upload_types.dart';

import '../../helpers/fake_clock.dart';
import '../../helpers/fake_uploads_api.dart';
import '../../helpers/run_async_until.dart';
import '../../helpers/server_binding.dart';
import '../../helpers/test_database.dart';

typedef _Key = ({String sha256, int length});

// Independent fixtures: SHA-256 of "abc" and "abcd".
const _shaAbc =
    'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad';
const _shaAbcd =
    '88d4266fd4e6338d13b845fcf289579d209c897823b9217da3e161936f031589';

/// Step 1 as a fake: records every file it is asked about, in order (the
/// moment just before the file would be hashed), and answers a digest only
/// for the paths in [digests].
class _Shortcut implements PreparationShortcut {
  final asked = <String>[];
  final digests = <String, _Key>{};
  Future<void> Function(String path)? onLookup;

  @override
  Future<({String sha256, int length})?> lookup(
    String path,
    int length,
    int? mtimeMs,
  ) async {
    asked.add(path);
    await onLookup?.call(path);
    return digests[path];
  }
}

/// Step 4 as a fake: a row waiting for the digests of [rows], whatever run
/// it belongs to.
class _ReattachOf implements ReattachLookup {
  _ReattachOf(this.rows);
  final Map<String, String> rows;

  @override
  Future<String?> waitingIntentFor(String sha256, int length) async =>
      rows[sha256];
}

/// `askAgain` as a fake: every call returns a future the test completes.
class _AskAgain {
  final waits = <Completer<void>>[];
  Future<void> call() {
    final c = Completer<void>();
    waits.add(c);
    return c.future;
  }
}

void main() {
  late Directory dir;
  late AppDatabase db;
  late ServerBindingRepository binding;
  late FakeClock clock;
  late String token;
  late UploadRunStore runs;
  late _Shortcut shortcut;
  late FakeKnownFiles known;
  late _AskAgain askAgain;
  late int passesRequested;

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('upload_preparation_test');
    db = testDatabase();
    binding = ServerBindingRepository(db);
    clock = FakeClock(startUtcMs: 5000);
    token = await seedTestBinding(db, reconciled: true);
    runs = UploadRunStore(db: db, binding: binding, clock: clock);
    shortcut = _Shortcut();
    known = FakeKnownFiles(answer: (_) async => {});
    askAgain = _AskAgain();
    passesRequested = 0;
  });
  tearDown(() async {
    dir.deleteSync(recursive: true);
  });

  Future<FileUploadSource> file(String name, String content) async {
    final f = File('${dir.path}/$name')..writeAsStringSync(content);
    return FileUploadSource.open(f.path);
  }

  Future<UploadRun> newRun(int files) => runs.create(
    token,
    kind: 'files',
    label: 'Selected files',
    autoImport: false,
    filesFound: files,
  );

  Future<UploadRun> newAutoRun(int files) => runs.create(
    token,
    kind: 'files',
    label: 'Selected files',
    autoImport: true,
    filesFound: files,
  );

  UploadPreparation build({
    UploadLimits limits = const UploadLimits(),
    ReattachLookup reattach = noReattach,
    String Function()? newUuid,
    String Function()? newBatchUuid,
  }) {
    var n = 0;
    return UploadPreparation(
      shortcut: shortcut,
      known: known,
      reattach: reattach,
      askAgain: askAgain.call,
      bindingToken: token,
      limits: limits,
      intents: UploadIntentStore(db: db, binding: binding, clock: clock),
      runs: runs,
      submissions: DurableSubmission(db: db, binding: binding, clock: clock),
      clock: clock,
      onBatchStored: () => passesRequested++,
      newUuid: newUuid ?? () => 'u-${(++n).toString().padLeft(4, '0')}',
      newBatchUuid: newBatchUuid,
    );
  }

  Future<List<Map<String, Object?>>> intents() async => [
    for (final r
        in await db
            .customSelect(
              'SELECT item_uuid, batch_uuid, selection_index, display_name, '
              'expected_sha256, expected_length, last_state, run_id '
              'FROM upload_intents ORDER BY item_uuid',
            )
            .get())
      r.data,
  ];

  Future<List<List<String>>> batches() async => [
    for (final r
        in await db
            .customSelect(
              'SELECT frozen_body_json FROM durable_submissions '
              "WHERE kind = 'upload_allocation' ORDER BY operation_uuid",
            )
            .get())
      [
        for (final item
            in (jsonDecode(r.data['frozen_body_json'] as String)
                    as Map)['items']
                as List)
          (item as Map)['filename'] as String,
      ],
  ];

  test(
    'files are prepared in order and every unknown file is queued',
    () async {
      final sources = [
        await file('a.flac', 'abc'),
        await file('b.flac', 'abcd'),
        await file('c.flac', 'abcde'),
      ];
      final run = await newRun(3);

      await build(
        limits: const UploadLimits(maxFilesPerBatch: 2),
      ).run(run, sources);

      expect(shortcut.asked, [for (final s in sources) s.path]);
      expect(await batches(), [
        ['a.flac', 'b.flac'],
        ['c.flac'],
      ]);
      final rows = await intents();
      expect(rows.map((r) => r['display_name']), [
        'a.flac',
        'b.flac',
        'c.flac',
      ]);
      expect(rows.map((r) => r['run_id']).toSet(), {run.runId});
      expect(rows.map((r) => r['last_state']).toSet(), {'allocating'});
      expect(rows.first['expected_sha256'], _shaAbc);
      expect(rows[1]['expected_sha256'], _shaAbcd);
      expect(passesRequested, 2);
      final stored = await runs.find(token, run.runId);
      expect(stored!.filesPrepared, 3);
      expect(stored.leftOut, 0);
    },
  );

  test('batches made in the same millisecond list in the order they were '
      'made', () async {
    final sources = [
      for (final n in ['a', 'b', 'c', 'd', 'e', 'f', 'g'])
        // Distinct contents: a repeated file would be left out of the run.
        await file('$n.flac', '$n$n$n'),
    ];
    final run = await newRun(7);
    var n = 0;

    await build(
      limits: const UploadLimits(maxFilesPerBatch: 2),
      newUuid: () => 'u-${9999 - ++n}',
      newBatchUuid: OrderedBatchIds(clock, random: Random(1)).next,
    ).run(run, sources);

    final rows = await db
        .customSelect(
          'SELECT batch_uuid, MIN(display_name) AS first FROM upload_intents '
          'GROUP BY batch_uuid ORDER BY MIN(created_at), batch_uuid',
        )
        .get();
    expect(
      [for (final r in rows) r.data['first']],
      ['a.flac', 'c.flac', 'e.flac', 'g.flac'],
    );
    final stored = await intents();
    expect(stored, hasLength(7));
    for (final r in stored) {
      expect(r['item_uuid'] as String, startsWith('u-'));
      expect(r['batch_uuid'] as String, isNot(startsWith('u-')));
    }
  });

  test('a repeated digest and length is left out and not queued', () async {
    final sources = [
      await file('a.flac', 'abc'),
      await file('copy-of-a.flac', 'abc'),
      await file('b.flac', 'abcd'),
    ];
    final run = await newRun(3);

    await build().run(run, sources);

    expect((await intents()).map((r) => r['display_name']), [
      'a.flac',
      'b.flac',
    ]);
    final stored = await runs.find(token, run.runId);
    expect(stored!.leftOut, 1);
    expect(stored.filesPrepared, 3);
  });

  test('a source tells whether its file is still as it was selected', () async {
    final source = await file('a.flac', 'abc');
    expect(await source.unchangedSinceSelected(), isTrue);

    final unknownTime = FileUploadSource(
      path: source.path,
      displayName: 'a.flac',
      length: source.length,
    );
    expect(await unknownTime.unchangedSinceSelected(), isTrue);

    final otherLength = FileUploadSource(
      path: source.path,
      displayName: 'a.flac',
      length: source.length + 1,
      mtimeMs: source.mtimeMs,
    );
    expect(await otherLength.unchangedSinceSelected(), isFalse);

    File(source.path).setLastModifiedSync(
      DateTime.fromMillisecondsSinceEpoch(source.mtimeMs! + 5000),
    );
    expect(await source.unchangedSinceSelected(), isFalse);
    expect(await unknownTime.unchangedSinceSelected(), isTrue);

    File(source.path).deleteSync();
    expect(await source.unchangedSinceSelected(), isFalse);
  });

  test(
    'a file whose modification time changed while it was read is left out',
    () async {
      final changed = await file('a.flac', 'abc');
      File(changed.path).setLastModifiedSync(
        DateTime.fromMillisecondsSinceEpoch(changed.mtimeMs! + 5000),
      );
      final sources = [changed, await file('b.flac', 'abcd')];
      final run = await newRun(2);

      await build().run(run, sources);

      expect((await intents()).map((r) => r['display_name']), ['b.flac']);
      expect((await runs.find(token, run.runId))!.leftOut, 1);
    },
  );

  test('a file whose length changed while it was read is left out', () async {
    final changed = await file('a.flac', 'abc');
    File(changed.path).writeAsStringSync('abcdef');
    final run = await newRun(1);

    await build().run(run, [changed]);

    expect(await intents(), isEmpty);
    expect((await runs.find(token, run.runId))!.leftOut, 1);
  });

  test('files left out before hashing are counted: empty, too large, '
      'unreadable', () async {
    final gone = await file('gone.flac', 'abc');
    File(gone.path).deleteSync();
    final sources = [
      await file('empty.flac', ''),
      await file('large.flac', 'abcdef'),
      gone,
      await file('ok.flac', 'abc'),
    ];
    final run = await newRun(4);

    await build(
      limits: const UploadLimits(maxFileBytes: SizeLimitBytes(5)),
    ).run(run, sources);

    expect((await intents()).map((r) => r['display_name']), ['ok.flac']);
    final stored = await runs.find(token, run.runId);
    expect(stored!.leftOut, 3);
    expect(stored.filesPrepared, 4);
  });

  test('each file left out for a reason a person is told is reported once '
      'with its name; a repeated file is counted and not reported', () async {
    final gone = await file('gone.flac', 'abc');
    File(gone.path).deleteSync();
    final changed = await file('changed.flac', 'abcd');
    File(changed.path).setLastModifiedSync(
      DateTime.fromMillisecondsSinceEpoch(changed.mtimeMs! + 5000),
    );
    final sources = [
      await file('empty.flac', ''),
      await file('large.flac', 'abcdef'),
      gone,
      changed,
      await file('ok.flac', 'abc'),
      await file('copy-of-ok.flac', 'abc'),
    ];
    final run = await newRun(6);
    final reported = <(String, LeftOutReason)>[];

    await build(
      limits: const UploadLimits(maxFileBytes: SizeLimitBytes(5)),
    ).run(
      run,
      sources,
      onLeftOut: (f) => reported.add((f.displayName, f.reason)),
    );

    expect(reported, [
      ('empty.flac', LeftOutReason.empty),
      ('large.flac', LeftOutReason.tooLarge),
      ('gone.flac', LeftOutReason.unreadable),
      ('changed.flac', LeftOutReason.changedWhileReading),
    ]);
    expect((await intents()).map((r) => r['display_name']), ['ok.flac']);
    expect((await runs.find(token, run.runId))!.leftOut, 5);
  });

  test('each stored batch\'s UUID is reported in order', () async {
    final sources = [
      await file('a.flac', 'abc'),
      await file('b.flac', 'abcd'),
      await file('c.flac', 'abcde'),
    ];
    final run = await newRun(3);
    final reported = <String>[];

    await build(
      limits: const UploadLimits(maxFilesPerBatch: 2),
    ).run(run, sources, onBatchUuid: reported.add);

    final stored = await db
        .customSelect(
          'SELECT batch_uuid FROM upload_intents '
          'GROUP BY batch_uuid ORDER BY MIN(item_uuid)',
        )
        .get();
    expect(reported, [for (final r in stored) r.data['batch_uuid']]);
    expect(reported, ['u-0001', 'u-0004']);
  });

  test(
    'a batch is stored when full, split by the advertised byte limit',
    () async {
      final sources = [
        await file('a.flac', 'abc'),
        await file('b.flac', 'xyz'),
        await file('c.flac', 'abcd'),
      ];
      final run = await newRun(3);

      await build(
        limits: const UploadLimits(maxBatchBytes: 6),
      ).run(run, sources);

      expect(await batches(), [
        ['a.flac', 'b.flac'],
        ['c.flac'],
      ]);
    },
  );

  test('of the server known statuses only a picked file the library has gets '
      'a row, a finished one', () async {
    final sources = [
      await file('in-library.flac', 'abc'),
      await file('waiting.flac', 'abcd'),
      await file('failed.flac', 'abcde'),
      await file('new.flac', 'abcdef'),
    ];
    final run = await newRun(4);
    known.answer = (files) async => {
      files[0]: KnownFileStatus.inLibrary,
      files[1]: KnownFileStatus.waiting,
      files[2]: KnownFileStatus.failedBefore,
    };

    await build().run(run, sources);

    expect(
      {for (final r in await intents()) r['display_name']: r['last_state']},
      {'in-library.flac': 'duplicate', 'new.flac': 'allocating'},
    );
    final stored = await runs.find(token, run.runId);
    expect(stored!.alreadyOnServer, isNull);
    expect(stored.leftOut, 2);
    expect(stored.filesPrepared, 4);
  });

  test('the server known statuses waiting and failed before are named in the '
      'notice', () async {
    final sources = [
      await file('waiting.flac', 'abcd'),
      await file('failed.flac', 'abcde'),
      await file('library.flac', 'abc'),
      await file('new.flac', 'abcdef'),
    ];
    final run = await newRun(4);
    known.answer = (files) async => {
      files[0]: KnownFileStatus.waiting,
      files[1]: KnownFileStatus.failedBefore,
      files[2]: KnownFileStatus.inLibrary,
    };
    final reported = <(String, LeftOutReason)>[];

    await build().run(
      run,
      sources,
      onLeftOut: (f) => reported.add((f.displayName, f.reason)),
    );

    expect(reported, [
      ('waiting.flac', LeftOutReason.waitingOnServer),
      ('failed.flac', LeftOutReason.failedBefore),
    ]);
    expect((await runs.find(token, run.runId))!.leftOut, 2);
  });

  test(
    'a file that takes over a waiting row of another run is counted in '
    'a group of this run, so its groups add up to what was prepared',
    () async {
      final sources = [
        await file('a.flac', 'abc'),
        await file('b.flac', 'abcd'),
      ];
      final run = await newRun(2);
      final reported = <(String, LeftOutReason)>[];

      await build(reattach: _ReattachOf({_shaAbc: 'other-runs-row'})).run(
        run,
        sources,
        onLeftOut: (f) => reported.add((f.displayName, f.reason)),
      );

      expect((await intents()).map((r) => r['display_name']), ['b.flac']);
      final stored = await runs.find(token, run.runId);
      expect(stored!.filesPrepared, 2);
      expect(stored.leftOut, 1);
      // A count of a left-out file always comes with a line naming it.
      expect(reported, [('a.flac', LeftOutReason.sentWithEarlierUpload)]);
    },
  );

  test('a withheld token queues none of the call\'s files; the next files are '
      'still hashed; after askAgain the same files are asked first', () async {
    final sources = [
      await file('a.flac', 'abc'),
      await file('b.flac', 'abcd'),
      await file('c.flac', 'abcde'),
      await file('d.flac', 'abcdef'),
    ];
    final run = await newRun(4);
    var throws = true;
    known.answer = (files) async {
      if (throws) throw const TokenWithheldException();
      return {};
    };

    var finished = false;
    final running = build(
      limits: const UploadLimits(maxFilesPerBatch: 2),
    ).run(run, sources).then((_) => finished = true);
    await turnsUntil(
      () => askAgain.waits.isNotEmpty,
      reason: 'the preparation waits to ask again',
    );

    expect(known.calls, hasLength(1));
    expect(shortcut.asked, [for (final s in sources) s.path]);
    expect(await intents(), isEmpty);

    throws = false;
    askAgain.waits.single.complete();
    await running;

    expect(finished, isTrue);
    expect(known.calls, hasLength(2));
    expect(known.calls[1].take(2), known.calls[0]);
    expect(known.calls[1], hasLength(4));
    expect(await batches(), [
      ['a.flac', 'b.flac'],
      ['c.flac', 'd.flac'],
    ]);
  });

  test('after a withheld call, 250 more files are hashed before the server '
      'answers', () async {
    final sources = <FileUploadSource>[];
    for (var i = 0; i < 250; i++) {
      final path = '${dir.path}/never-read-$i.flac';
      sources.add(
        FileUploadSource(
          path: path,
          displayName: 'f$i.flac',
          length: i + 1,
          mtimeMs: 1,
        ),
      );
      shortcut.digests[path] = (sha256: 'h$i', length: i + 1);
    }
    final run = await newRun(250);
    var throws = true;
    known.answer = (files) async {
      if (throws) throw const TokenWithheldException();
      return {};
    };

    final running = build(
      limits: const UploadLimits(maxFilesPerBatch: 2),
    ).run(run, sources);
    await turnsUntil(
      () => shortcut.asked.length == 250,
      reason: 'every file is hashed while the server cannot be asked',
    );

    expect(shortcut.asked, [for (final s in sources) s.path]);
    expect(askAgain.waits.single.isCompleted, isFalse);
    expect(known.calls, hasLength(1));
    expect(await intents(), isEmpty);

    throws = false;
    askAgain.waits.single.complete();
    await running;

    expect(known.calls.map((c) => c.length), [2, 200, 50]);
    expect(known.calls[1].take(2), known.calls[0]);
    expect(await intents(), hasLength(250));
  });

  test('another failure is asked again only after the retry delay', () async {
    final run = await newRun(1);
    var throws = true;
    known.answer = (files) async {
      if (throws) throw StateError('server fault');
      return {};
    };
    final running = build().run(run, [await file('a.flac', 'abc')]);
    await turnsUntil(
      () => known.calls.isNotEmpty,
      reason: 'the first call is made',
    );
    throws = false;
    await turnsUntil(
      () => askAgain.waits.isNotEmpty,
      reason: 'the preparation waits to ask again',
    );

    clock.advance(knownFilesRetryDelay - const Duration(seconds: 1));
    askAgain.waits[0].complete();
    await turnsUntil(
      () => askAgain.waits.length == 2,
      reason: 'a pass before the delay does not count',
    );
    expect(known.calls, hasLength(1));

    clock.advance(const Duration(seconds: 1));
    askAgain.waits[1].complete();
    await running;

    expect(known.calls, hasLength(2));
    expect((await intents()).map((r) => r['display_name']), ['a.flac']);
  });

  test('stop() during the wait asks and queues nothing more', () async {
    final run = await newRun(1);
    known.answer = (_) async => throw const TokenWithheldException();
    final preparation = build();
    final running = preparation.run(run, [await file('a.flac', 'abc')]);
    await turnsUntil(
      () => askAgain.waits.isNotEmpty,
      reason: 'the preparation waits to ask again',
    );

    preparation.stop();
    await running;

    expect(known.calls, hasLength(1));
    expect(await intents(), isEmpty);
    expect(await batches(), isEmpty);
  });

  test('the server is asked about at most 200 files per call', () async {
    final sources = <FileUploadSource>[];
    for (var i = 0; i < 450; i++) {
      final path = '${dir.path}/never-read-$i.flac';
      sources.add(
        FileUploadSource(
          path: path,
          displayName: 'f$i.flac',
          length: i + 1,
          mtimeMs: 1,
        ),
      );
      shortcut.digests[path] = (sha256: 'h$i', length: i + 1);
    }
    final run = await newRun(450);

    await build().run(run, sources);

    expect(known.calls.map((c) => c.length), [200, 200, 50]);
    expect(known.calls.first.first, (sha256: 'h0', length: 1));
    expect((await intents()), hasLength(450));
  });

  test('the first batch is stored before the last file is hashed, and '
      'filesPrepared grows as files are prepared', () async {
    final sources = [
      await file('a.flac', 'abc'),
      await file('b.flac', 'abcd'),
      await file('c.flac', 'abcde'),
    ];
    final run = await newRun(3);
    final batchesBeforeEach = <int>[];
    final preparedBeforeEach = <int?>[];
    shortcut.onLookup = (_) async {
      batchesBeforeEach.add((await batches()).length);
      preparedBeforeEach.add(
        (await runs.find(token, run.runId))!.filesPrepared,
      );
    };

    await build(
      limits: const UploadLimits(maxFilesPerBatch: 1),
    ).run(run, sources);

    expect(batchesBeforeEach.last, greaterThanOrEqualTo(1));
    expect(preparedBeforeEach.last, greaterThanOrEqualTo(1));
    expect((await runs.find(token, run.runId))!.filesPrepared, 3);
  });

  List<UploadIntentRecord> recordsOf(String batchUuid) => [
    for (var i = 0; i < 2; i++)
      UploadIntentRecord(
        itemUuid: 'item-$i',
        batchUuid: batchUuid,
        parentItemUuid: null,
        selectionIndex: i,
        displayName: 'f$i.flac',
        lastState: UploadIntentState.allocating,
        lastErrorCode: null,
        operationUuid: null,
        transferOperationUuid: null,
        reviewGeneration: null,
        draftJson: null,
        localBindingId: token,
        createdAtMs: 1,
        updatedAtMs: 1,
        expectedLength: 3,
        expectedSha256: _shaAbc,
        descriptor: UploadSourceDescriptor(
          path: '/x/f$i.flac',
          length: 3,
          sha256: _shaAbc,
          mtimeMs: null,
        ),
        runId: null,
        sourcePath: '/x/f$i.flac',
      ),
  ];

  test(
    'an automatic run puts auto_import true in the frozen allocation',
    () async {
      final sources = [
        await file('a.flac', 'abc'),
        await file('b.flac', 'abcd'),
      ];
      final run = await newAutoRun(2);

      await build().run(run, sources);

      final rows = await db
          .customSelect(
            'SELECT frozen_body_json FROM durable_submissions '
            "WHERE kind = 'upload_allocation'",
          )
          .get();
      expect(rows, hasLength(1));
      final body =
          jsonDecode(rows.single.data['frozen_body_json'] as String) as Map;
      expect(body['auto_import'], isTrue);
    },
  );

  test(
    'a run that is not automatic leaves auto_import out of the allocation',
    () async {
      final sources = [await file('a.flac', 'abc')];
      final run = await newRun(1);

      await build().run(run, sources);

      final rows = await db
          .customSelect(
            'SELECT frozen_body_json FROM durable_submissions '
            "WHERE kind = 'upload_allocation'",
          )
          .get();
      final body =
          jsonDecode(rows.single.data['frozen_body_json'] as String) as Map;
      expect(body.containsKey('auto_import'), isFalse);
    },
  );

  test('the body built again from the same run and intents is equal', () async {
    final auto = await newAutoRun(2);
    final plain = await newRun(2);
    final intents = recordsOf('batch-1');

    final first = allocationRequestOf(auto, intents).toFrozenJson();
    final again = allocationRequestOf(auto, intents).toFrozenJson();
    expect(again, first);
    expect((jsonDecode(first) as Map<String, Object?>)['auto_import'], isTrue);
    expect(
      (jsonDecode(allocationRequestOf(plain, intents).toFrozenJson())
              as Map<String, Object?>)
          .containsKey('auto_import'),
      isFalse,
    );
    expect(
      (jsonDecode(allocationRequestOf(null, intents).toFrozenJson())
              as Map<String, Object?>)
          .containsKey('auto_import'),
      isFalse,
    );
  });
}
