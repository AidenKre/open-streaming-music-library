// Adding files. Every selected file is hashed by streaming; a zero-byte file is
// left out before the allocation (the server refuses the whole batch for one),
// as is a file over a known `max_file_bytes`; selections are split into batches
// by the known count and byte limits. Each batch's intents are written
// `allocating` and its allocation request is frozen in a durable submission
// (operation id = batch UUID) before anything is sent. The gate here never
// verifies, so nothing is sent: the persisted state is what is asserted.
import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show TableUpdateQuery;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart' hide UploadRun;
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/background/backoff_schedule.dart';
import 'package:frontend/services/feature_providers.dart';
import 'package:frontend/services/operations/durable_submission.dart';
import 'package:frontend/services/uploads/upload_folder_walk.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:frontend/services/uploads/upload_manager.dart';
import 'package:frontend/services/uploads/upload_preparation.dart';
import 'package:frontend/services/uploads/upload_run_store.dart';
import 'package:frontend/services/uploads/upload_source.dart';

import '../../helpers/devices.dart';
import '../../helpers/fake_clock.dart';
import '../../helpers/fake_uploads_api.dart';
import '../../helpers/run_async_until.dart';
import '../../helpers/server_binding.dart';
import '../../helpers/test_database.dart';
import '../../helpers/upload_manager_harness.dart';

// Independent fixtures: SHA-256 of "abc" and "abcd".
const _shaAbc =
    'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad';
const _shaAbcd =
    '88d4266fd4e6338d13b845fcf289579d209c897823b9217da3e161936f031589';

Future<List<Map<String, Object?>>> _intents(AppDatabase db) async => [
  for (final r
      in await db
          .customSelect(
            'SELECT item_uuid, batch_uuid, selection_index, display_name, '
            'expected_sha256, expected_length, last_state, local_binding_id, '
            'run_id FROM upload_intents ORDER BY batch_uuid, selection_index',
          )
          .get())
    r.data,
];

Future<List<Map<String, Object?>>> _submissions(AppDatabase db) async => [
  for (final r
      in await db
          .customSelect(
            'SELECT operation_uuid, kind, frozen_body_json, state, '
            'local_binding_id FROM durable_submissions ORDER BY operation_uuid',
          )
          .get())
    r.data,
];

void main() {
  late Directory dir;
  late AppDatabase db;
  late ServerBindingRepository binding;
  late FakeClock clock;
  late ControlledGate gate;
  late FakeUploadsApi api;
  late String token;
  late UploadManager manager;
  AdvertisedFeature<UploadsFeature>? feature;
  late UploadRunStore runs;
  late bool importWithoutReview;
  late PreparationShortcut shortcut;

  Future<FileUploadSource> file(String name, List<int> bytes) async {
    final f = File('${dir.path}/$name')..writeAsBytesSync(bytes);
    return FileUploadSource.open(f.path);
  }

  UploadManager build({
    UploadIntentStore? intents,
    String Function()? newBatchUuid,
  }) {
    var n = 0;
    return UploadManager(
      api: api,
      submissions: DurableSubmission(db: db, binding: binding, clock: clock),
      intents:
          intents ?? UploadIntentStore(db: db, binding: binding, clock: clock),
      binding: binding,
      gate: gate.gate,
      clock: clock,
      feature: () async => feature,
      isOffline: () => false,
      newUuid: () => 'u-${++n}',
      newBatchUuid: newBatchUuid,
      runs: runs,
      importWithoutReview: () => importWithoutReview,
      unfinishedDeletionJobs: () async => null,
      shortcut: shortcut,
      known: serverUnknown,
      reattach: noReattach,
      capabilities: linuxDevice,
    );
  }

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('osml_7b1d_add');
    db = testDatabase();
    binding = ServerBindingRepository(db);
    clock = FakeClock(startUtcMs: 9000);
    token = await seedTestBinding(db, reconciled: true);
    gate = ControlledGate(db); // never verified: nothing is sent
    api = FakeUploadsApi(gate: gate.gate);
    feature = const AdvertisedFeature(
      UploadsFeature(version: 1),
      fromCache: false,
    );
    runs = UploadRunStore(db: db, binding: binding, clock: clock);
    importWithoutReview = false;
    shortcut = noShortcut;
    manager = build();
    // Run in reverse order, then the database's own close: the manager is
    // quiesced first, the gate and the directory are released before the
    // database goes.
    addTearDown(() => dir.deleteSync(recursive: true));
    addTearDown(gate.dispose);
    addTearDown(manager.quiesce);
  });

  test('two files make one batch: intents allocating with their digests, '
      'and the allocation frozen under the batch id before any send', () async {
    final a = await file('a.flac', 'abc'.codeUnits);
    final b = await file('b.mp3', 'abcd'.codeUnits);

    final result = await manager.addFiles([a, b]);
    final runId = (await runs.forBinding(token)).single.runId;

    expect(result.batchUuids, ['u-1']);
    expect(result.leftOut, isEmpty);
    expect(await _intents(db), [
      {
        'item_uuid': 'u-2',
        'batch_uuid': 'u-1',
        'selection_index': 0,
        'display_name': 'a.flac',
        'expected_sha256': _shaAbc,
        'expected_length': 3,
        'last_state': 'allocating',
        'local_binding_id': token,
        'run_id': runId,
      },
      {
        'item_uuid': 'u-3',
        'batch_uuid': 'u-1',
        'selection_index': 1,
        'display_name': 'b.mp3',
        'expected_sha256': _shaAbcd,
        'expected_length': 4,
        'last_state': 'allocating',
        'local_binding_id': token,
        'run_id': runId,
      },
    ]);
    expect(await _submissions(db), [
      {
        'operation_uuid': 'u-1',
        'kind': 'upload_allocation',
        'frozen_body_json':
            '{"batch_uuid":"u-1","items":['
            '{"item_uuid":"u-2","filename":"a.flac","byte_length":3,'
            '"sha256":"$_shaAbc"},'
            '{"item_uuid":"u-3","filename":"b.mp3","byte_length":4,'
            '"sha256":"$_shaAbcd"}]}',
        'state': 'prepared',
        'local_binding_id': token,
      },
    ]);
    expect(api.calls, isEmpty);
  });

  test(
    'batch ids come from their own generator, item ids from newUuid',
    () async {
      feature = const AdvertisedFeature(
        UploadsFeature(version: 1, limits: UploadLimits(maxFilesPerBatch: 2)),
        fromCache: false,
      );
      var m = 0;
      final ordered = build(newBatchUuid: () => 'b-${++m}');
      addTearDown(ordered.quiesce);
      final files = [
        // Distinct contents: a repeated file would be left out of the run.
        for (final n in ['a', 'b', 'c'])
          await file('$n.flac', '$n$n$n'.codeUnits),
      ];

      final result = await ordered.addFiles(files);

      expect(result.batchUuids, ['b-1', 'b-2']);
      final rows = await _intents(db);
      expect(rows, hasLength(3));
      for (final r in rows) {
        expect(r['item_uuid'] as String, startsWith('u-'));
      }
    },
  );

  test('a zero-byte file is left out with its reason; the rest is '
      'allocated', () async {
    final empty = await file('empty.flac', const []);
    final a = await file('a.flac', 'abc'.codeUnits);

    final result = await manager.addFiles([empty, a]);

    expect(
      [for (final l in result.leftOut) (l.displayName, l.reason)],
      [('empty.flac', LeftOutReason.empty)],
    );
    expect([for (final r in await _intents(db)) r['display_name']], ['a.flac']);
  });

  test('only zero-byte files: nothing is written', () async {
    final empty = await file('empty.flac', const []);
    final result = await manager.addFiles([empty]);
    expect(result.batchUuids, isEmpty);
    expect(result.leftOut.single.reason, LeftOutReason.empty);
    expect(await _intents(db), isEmpty);
    expect(await _submissions(db), isEmpty);
  });

  test('a file over a known max_file_bytes is left out as too large; an '
      'unknown limit leaves the decision to the server', () async {
    feature = const AdvertisedFeature(
      UploadsFeature(
        version: 1,
        limits: UploadLimits(maxFileBytes: SizeLimitBytes(3)),
      ),
      fromCache: false,
    );
    final a = await file('a.flac', 'abc'.codeUnits);
    final big = await file('big.flac', 'abcd'.codeUnits);

    final result = await manager.addFiles([a, big]);
    expect(
      [for (final l in result.leftOut) (l.displayName, l.reason)],
      [('big.flac', LeftOutReason.tooLarge)],
    );
    expect([for (final r in await _intents(db)) r['display_name']], ['a.flac']);

    feature = const AdvertisedFeature(
      UploadsFeature(version: 1),
      fromCache: false,
    );
    final again = await manager.addFiles([big]);
    expect(again.leftOut, isEmpty);
    expect(again.batchUuids, hasLength(1));
  });

  test('no per-file limit and an unknown one both leave no file out as too '
      'large', () async {
    for (final limit in <SizeLimit>[
      const SizeLimitNone(),
      const SizeLimitUnknown(),
    ]) {
      feature = AdvertisedFeature(
        UploadsFeature(version: 1, limits: UploadLimits(maxFileBytes: limit)),
        fromCache: false,
      );
      final big = await file('big-${limit.runtimeType}.flac', 'abcd'.codeUnits);
      final result = await manager.addFiles([big]);
      expect(result.leftOut, isEmpty, reason: '${limit.runtimeType}');
      expect(result.batchUuids, hasLength(1));
    }
  });

  test('a single file above max_batch_bytes is a batch of its own', () async {
    feature = const AdvertisedFeature(
      UploadsFeature(version: 1, limits: UploadLimits(maxBatchBytes: 5)),
      fromCache: false,
    );
    final a = await file('a.flac', 'abc'.codeUnits); // 3
    final big = await file('big.flac', 'abcdefghij'.codeUnits); // 10 > 5
    final c = await file('c.flac', 'xyz'.codeUnits); // 3

    final result = await manager.addFiles([a, big, c]);

    expect(result.leftOut, isEmpty);
    final rows = await _intents(db);
    List<Object?> batch(int i) => [
      for (final r in rows)
        if (r['batch_uuid'] == result.batchUuids[i]) r['display_name'],
    ];
    expect(result.batchUuids, hasLength(3));
    expect(
      [batch(0), batch(1), batch(2)],
      [
        ['a.flac'],
        ['big.flac'],
        ['c.flac'],
      ],
    );
  });

  test('a known max_files_per_batch splits the selection in order', () async {
    feature = const AdvertisedFeature(
      UploadsFeature(version: 1, limits: UploadLimits(maxFilesPerBatch: 2)),
      fromCache: false,
    );
    final files = [
      // Distinct contents: a repeated file would be left out of the run.
      for (final n in ['a', 'b', 'c'])
        await file('$n.flac', '$n$n$n'.codeUnits),
    ];

    final result = await manager.addFiles(files);

    expect(result.batchUuids, hasLength(2));
    final rows = await _intents(db);
    final byBatch = <Object?, List<Object?>>{};
    for (final r in rows) {
      byBatch.putIfAbsent(r['batch_uuid'], () => []).add(r['display_name']);
    }
    expect(byBatch[result.batchUuids[0]], ['a.flac', 'b.flac']);
    expect(byBatch[result.batchUuids[1]], ['c.flac']);
    expect(
      [for (final s in await _submissions(db)) s['operation_uuid']]..sort(),
      [...result.batchUuids]..sort(),
    );
  });

  test('a known max_batch_bytes splits the selection so no batch exceeds '
      'it', () async {
    feature = const AdvertisedFeature(
      UploadsFeature(version: 1, limits: UploadLimits(maxBatchBytes: 7)),
      fromCache: false,
    );
    final a = await file('a.flac', 'abc'.codeUnits); // 3
    final b = await file('b.flac', 'abcd'.codeUnits); // 4
    final c = await file('c.flac', 'xyz'.codeUnits); // 3, not a repeat of a

    final result = await manager.addFiles([a, b, c]);

    expect(result.batchUuids, hasLength(2));
    final rows = await _intents(db);
    expect(
      [
        for (final r in rows)
          if (r['batch_uuid'] == result.batchUuids[0]) r['display_name'],
      ],
      ['a.flac', 'b.flac'],
    );
    expect(
      [
        for (final r in rows)
          if (r['batch_uuid'] == result.batchUuids[1]) r['display_name'],
      ],
      ['c.flac'],
    );
  });

  test('a file that can no longer be read is left out as unreadable', () async {
    final gone = await file('gone.flac', 'abc'.codeUnits);
    File(gone.path).deleteSync();
    final a = await file('a.flac', 'abcd'.codeUnits);

    final result = await manager.addFiles([gone, a]);

    expect(
      [for (final l in result.leftOut) (l.displayName, l.reason)],
      [('gone.flac', LeftOutReason.unreadable)],
    );
    expect([for (final r in await _intents(db)) r['display_name']], ['a.flac']);
  });

  test('without the uploads block nothing is hashed or written', () async {
    feature = null;
    final a = await file('a.flac', 'abc'.codeUnits);
    await expectLater(
      manager.addFiles([a]),
      throwsA(isA<UploadsUnavailable>()),
    );
    expect(await _intents(db), isEmpty);
    expect(await _submissions(db), isEmpty);
  });

  test('a block read from the cache may record the selection (nothing is '
      'sent from it)', () async {
    feature = const AdvertisedFeature(
      UploadsFeature(version: 1),
      fromCache: true,
    );
    final a = await file('a.flac', 'abc'.codeUnits);
    final result = await manager.addFiles([a]);
    expect(result.batchUuids, hasLength(1));
    expect(api.calls, isEmpty);
  });

  test('after a reset (no binding row) nothing is written', () async {
    await binding.fence();
    final a = await file('a.flac', 'abc'.codeUnits);
    await expectLater(
      manager.addFiles([a]),
      throwsA(isA<UploadsUnavailable>()),
    );
    expect(await _intents(db), isEmpty);
  });

  test('a selection becomes a files run labelled "Selected files", with the '
      'setting at the call and the selection\'s counts', () async {
    importWithoutReview = true;
    final a = await file('a.flac', 'abc'.codeUnits);
    final b = await file('b.mp3', 'abcd'.codeUnits);

    await manager.addFiles([a, b]);

    final run = (await runs.forBinding(token)).single;
    expect(run.kind, 'files');
    expect(run.label, 'Selected files');
    expect(run.rootPath, isNull);
    expect(run.autoImport, isTrue);
    expect(run.filesFound, 2);
    expect(run.bytesFound, 7);
    expect(run.filesPrepared, 2);
    expect((await _intents(db)).map((r) => r['run_id']).toSet(), {run.runId});
  });

  test('the setting changed while preparation runs leaves the run\'s '
      'autoImport as it was at the call', () async {
    importWithoutReview = false;
    shortcut = _FlipSetting(() => importWithoutReview = true);
    await manager.quiesce();
    manager = build();
    final a = await file('a.flac', 'abc'.codeUnits);

    await manager.addFiles([a]);

    expect(importWithoutReview, isTrue);
    expect((await runs.forBinding(token)).single.autoImport, isFalse);
  });

  test('a quiesce() while the run is being created leaves no file read and '
      'no intent written', () async {
    final held = Completer<AdvertisedFeature<UploadsFeature>?>();
    await manager.quiesce();
    var n = 0;
    manager = UploadManager(
      api: api,
      submissions: DurableSubmission(db: db, binding: binding, clock: clock),
      intents: UploadIntentStore(db: db, binding: binding, clock: clock),
      binding: binding,
      gate: gate.gate,
      clock: clock,
      feature: () => held.future,
      isOffline: () => false,
      newUuid: () => 'u-${++n}',
      runs: runs,
      importWithoutReview: () => importWithoutReview,
      unfinishedDeletionJobs: () async => null,
      capabilities: linuxDevice,
    );
    final a = _CountingSource(await file('a.flac', 'abc'.codeUnits));

    final adding = manager.addFiles([a]);
    await manager.quiesce();
    held.complete(feature);
    final result = await adding;

    expect(a.opens, 0);
    expect(await _intents(db), isEmpty);
    expect(result.batchUuids, isEmpty);
    expect(result.leftOut, isEmpty);
  });

  group('a preparation that broke off', () {
    setUp(() async {
      feature = const AdvertisedFeature(
        UploadsFeature(version: 1, limits: UploadLimits(maxFilesPerBatch: 2)),
        fromCache: false,
      );
      await manager.quiesce();
      // The second batch's write fails, as on a full disk.
      manager = build(
        intents: _FailingSecondInsert(db: db, binding: binding, clock: clock),
      );
    });

    test('a folder run waits for its folder, and the same folder continues '
        'it with the files not prepared', () async {
      final folder = Directory('${dir.path}/Music')..createSync();
      final files = [
        for (var i = 0; i < 6; i++)
          File('${folder.path}/f$i.flac')..writeAsStringSync('content $i'),
      ];
      final bytes = files.fold<int>(0, (n, f) => n + f.lengthSync());

      await expectLater(
        manager.addFolder(
          folder.path,
          FolderWalkResult(audioFiles: files, bytesFound: bytes, otherFiles: 0),
          autoImport: false,
        ),
        throwsA(isA<StateError>()),
      );

      final run = (await runs.forBinding(token)).single;
      expect(run.state, UploadRunState.needsFolder);
      expect(run.filesFound, 6);
      expect(run.filesPrepared, 2);

      final sending = db
          .tableUpdates(TableUpdateQuery.onTableName('upload_runs'))
          .asyncMap((_) => runs.find(token, run.runId))
          .firstWhere((r) => r?.state == UploadRunState.sending);
      expect(await manager.continueFolderRun(run.runId, folder.path), isTrue);
      final continued = await withinTime(
        sending,
        reason: 'the continued run being prepared',
      );

      expect(continued!.filesPrepared, 6);
      expect(await _intents(db), hasLength(6));
    });

    test('a files run is cancelled; its stored batch is kept', () async {
      await expectLater(
        manager.addFiles([
          for (var i = 0; i < 4; i++)
            await file('f$i.flac', 'content $i'.codeUnits),
        ]),
        throwsA(isA<StateError>()),
      );

      final run = (await runs.forBinding(token)).single;
      expect(run.state, UploadRunState.cancelled);
      expect(run.filesFound, 4);
      expect(run.filesPrepared, 2);
      expect(await _intents(db), hasLength(2));
    });
  });

  group('a known-files call that threw', () {
    late UploadHarness h;
    late FakeKnownFiles known;

    setUp(() async {
      h = await UploadHarness.create();
      await h.manager.quiesce();
      known = FakeKnownFiles(
        answer: (_) async {
          if (known.calls.length == 1) {
            throw StateError('the server could not be asked');
          }
          return const {};
        },
      );
      var n = 0;
      h.manager = UploadManager(
        api: h.api,
        submissions: DurableSubmission(
          db: h.db,
          binding: h.binding,
          clock: h.clock,
        ),
        intents: h.store,
        binding: h.binding,
        gate: h.gate.gate,
        clock: h.clock,
        feature: () async => h.feature,
        isOffline: () => h.offline,
        runs: h.runs,
        importWithoutReview: () => false,
        unfinishedDeletionJobs: () async => null,
        known: known,
        newUuid: () => 'u-${++n}',
        timer: h.timers.call,
        passBackoff: BackoffSchedule(jitter: 0),
        transferBackoff: BackoffSchedule(jitter: 0),
        openSource: h.openSource,
        capabilities: linuxDevice,
      );
      await h.verify();
    });
    tearDown(() => h.dispose());

    List<ManualTimer> retryTimers() => [
      for (final t in h.timers.active)
        if (t.duration == knownFilesRetryDelay) t,
    ];

    test('is asked again once the delay has passed, with no other pass '
        'requested, and the files are queued', () async {
      final adding = h.manager.addFiles([await h.file('a.flac', 'abc')]);
      await turnsUntil(() => known.calls.length == 1, reason: 'the first call');
      await h.pump();

      // A pass before the delay is up does not ask again.
      h.clock.advance(const Duration(seconds: 10));
      h.manager.request('early', bypassBackoff: true);
      await h.pump();
      expect(known.calls, hasLength(1));

      // Nobody requests a pass; the manager's own timer does.
      h.clock.advance(const Duration(seconds: 25));
      expect(retryTimers(), hasLength(1));
      for (final t in retryTimers()) {
        t.fire();
      }
      await h.pump();
      expect(known.calls, hasLength(2));
      final result = await withinTurns(adding, reason: 'addFiles returned');
      expect(result.batchUuids, hasLength(1));
      expect(await h.intents(), hasLength(1));
      expect(retryTimers(), isEmpty);
    });

    test(
      'quiesce() while the timer is armed leaves no pending timer',
      () async {
        final adding = h.manager.addFiles([await h.file('a.flac', 'abc')]);
        await turnsUntil(
          () => known.calls.length == 1,
          reason: 'the first call',
        );
        await h.pump();
        expect(retryTimers(), hasLength(1));

        await h.manager.quiesce();

        expect(retryTimers(), isEmpty);
        await withinTurns(adding, reason: 'addFiles returned after quiesce');
      },
    );
  });
}

/// An intent store whose second insert fails (a write that fails, as on a
/// full disk); every other insert is written.
class _FailingSecondInsert extends UploadIntentStore {
  _FailingSecondInsert({
    required super.db,
    required super.binding,
    required super.clock,
  });

  var _inserts = 0;

  @override
  Future<void> insertAll(
    String bindingToken,
    List<NewUploadIntent> intents, {
    required String state,
  }) {
    if (++_inserts == 2) throw StateError('the write failed');
    return super.insertAll(bindingToken, intents, state: state);
  }
}

class _FlipSetting implements PreparationShortcut {
  _FlipSetting(this._flip);
  final void Function() _flip;

  @override
  Future<({String sha256, int length})?> lookup(
    String path,
    int length,
    int? mtimeMs,
  ) async {
    _flip();
    return null;
  }
}

/// A file whose reads are counted.
class _CountingSource extends FileUploadSource {
  _CountingSource(FileUploadSource file)
    : super(
        path: file.path,
        displayName: file.displayName,
        length: file.length,
        mtimeMs: file.mtimeMs,
      );

  int opens = 0;

  @override
  Stream<List<int>> openRead() {
    opens++;
    return super.openRead();
  }
}
