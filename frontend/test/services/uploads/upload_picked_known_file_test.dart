// Files the library already has, when they are added: each picked one gets a
// finished row and is counted by it; one met in a folder is only counted.
import 'dart:io';

import 'package:drift/drift.dart' show Value, Variable;
import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/dto/known_files_dtos.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/services/feature_providers.dart';
import 'package:frontend/services/operations/durable_submission.dart';
import 'package:frontend/services/session_service.dart';
import 'package:frontend/services/uploads/upload_folder_walk.dart';
import 'package:frontend/services/uploads/upload_manager.dart';
import 'package:frontend/services/uploads/upload_preparation.dart';
import 'package:frontend/services/uploads/upload_run_store.dart';
import 'package:frontend/services/uploads/uploads_notices.dart';
import 'package:frontend/services/uploads/uploads_overview.dart';
import 'package:frontend/services/uploads/uploads_overview_provider.dart';

import '../../helpers/fake_uploads_api.dart';
import '../../helpers/query_probes.dart';
import '../../helpers/run_async_until.dart' show waitForEmission;
import '../../helpers/test_container.dart';
import '../../helpers/upload_intent_record.dart';
import '../../helpers/upload_manager_harness.dart';

/// A harness whose server has every file of the lengths in [known].
Future<UploadHarness> _harness({
  required Set<int> known,
  ValueNotifier<bool>? visible,
}) async {
  final h = await UploadHarness.create(visible: visible);
  addTearDown(h.dispose);
  h.api.onKnownFiles = (files) async => [
    for (final f in files)
      if (known.contains(f.byteLength))
        KnownFile(
          sha256: f.sha256,
          byteLength: f.byteLength,
          status: KnownFileStatus.inLibrary,
        ),
  ];
  h.known = ApiServerKnownFiles(api: h.api);
  await h.manager.quiesce();
  h.manager = h.build();
  await h.verify();
  return h;
}

Future<UploadRun> _onlyRun(UploadHarness h) async =>
    (await h.runs.forBinding(h.token)).single;

/// A preparation of its own over the harness's stores, for a run the manager
/// does not prepare.
UploadPreparation _preparation(
  UploadHarness h, {
  UploadLimits limits = const UploadLimits(),
}) => UploadPreparation(
  shortcut: h.shortcut,
  known: h.known,
  reattach: h.reattach,
  askAgain: () async {},
  bindingToken: h.token,
  limits: limits,
  intents: h.store,
  runs: h.runs,
  submissions: DurableSubmission(db: h.db, binding: h.binding, clock: h.clock),
  clock: h.clock,
  onBatchStored: () {},
);

/// The run's line on the Uploads page, as the providers give it.
Future<String?> _runLine(UploadHarness h) async {
  final c = testContainer(
    db: h.db,
    offline: false,
    overrides: [
      uploadManagerProvider.overrideWithValue(h.manager),
      serverBlockedProvider.overrideWithValue(ServerBlockedReason.none),
      uploadsFeatureProvider.overrideWith((ref) async => h.feature),
    ],
  );
  final overview = await waitForEmission<UploadsOverview?>(
    subscribe: (onValue) => c
        .listen(
          uploadsOverviewProvider,
          (_, next) => onValue(next),
          fireImmediately: true,
        )
        .close,
    matches: (o) => o?.runs.firstOrNull?.tallyLine != null,
  );
  return overview!.runs.single.tallyLine;
}

void main() {
  _pickedTests();
  _folderTests();
  _countTests();
  _refusedTests();
}

void _pickedTests() {
  test('a picked file the library has gets one finished row; it is not sent, '
      'and the server is asked nothing about its row', () async {
    final visible = ValueNotifier(false);
    final h = await _harness(known: {3}, visible: visible);

    await h.manager.addFiles([await h.file('song.flac', 'abc')]);
    visible.value = true;
    await h.settlePass();

    final row = (await h.store.page(h.token, offset: 0, limit: 10)).single;
    expect((row.displayName, row.lastState), ('song.flac', 'duplicate'));
    expect(row.bytesOnThisDevice, isTrue);
    expect(h.api.calls.toSet(), {'knownFiles 1', 'listBatches'});
    final run = await _onlyRun(h);
    expect((run.alreadyOnServer, run.filesPrepared), (null, 1));
    expect(run.state, 'done');
    expect(await _runLine(h), '1 file · 1 skipped (already in your library)');
  });

  test('three such files among five give three rows in the order they were '
      'picked, and the other two are sent', () async {
    final h = await _harness(known: {1, 3, 5});

    await h.manager.addFiles([
      for (final (name, content) in [
        ('e.flac', '1'),
        ('d.flac', '22'),
        ('c.flac', '333'),
        ('b.flac', '4444'),
        ('a.flac', '55555'),
      ])
        await h.file(name, content),
    ]);

    final run = await _onlyRun(h);
    final rows = await h.store.forRun(h.token, run.runId);
    List<(String, int)> placesOf(bool finished) => [
      for (final r in rows)
        if ((r.lastState == 'duplicate') == finished)
          (r.displayName, r.selectionIndex),
    ];
    expect(placesOf(true), [('e.flac', 0), ('c.flac', 1), ('a.flac', 2)]);
    expect(placesOf(false), [('d.flac', 0), ('b.flac', 1)]);
    expect((run.alreadyOnServer, run.filesPrepared), (null, 5));
  });

  test(
    'a selection prepared again after a stop keeps one row for the file',
    () async {
      final h = await _harness(known: {3});
      final file = await h.file('song.flac', 'abc');
      await h.manager.addFiles([file]);
      final run = await _onlyRun(h);

      await _preparation(h).run(run, [file], resumed: true);

      expect(await h.store.forRun(h.token, run.runId), hasLength(1));
      final after = await _onlyRun(h);
      expect((after.alreadyOnServer, after.filesPrepared), (null, 1));
    },
  );

  test('a stop while the server\'s answer is handled leaves the finished row '
      'counted as prepared', () async {
    final h = await _harness(known: const {});
    h.known = FakeKnownFiles(
      answer: (files) async => knownAs({
        for (final f in files)
          if (f.length == 1)
            f: KnownFileStatus.inLibrary
          else if (f.length == 2)
            f: KnownFileStatus.waiting,
      }),
    );
    final run = await h.runs.create(
      h.token,
      kind: 'files',
      label: 'Selected files',
      autoImport: false,
      filesFound: 3,
    );

    // The third file alone fills a batch, so the three are one question.
    final preparation = _preparation(
      h,
      limits: const UploadLimits(maxBatchBytes: 6),
    );
    await preparation.run(run, [
      await h.file('had.flac', '1'),
      await h.file('waiting.flac', '22'),
      await h.file('new.flac', '666666'),
    ], onLeftOut: (_) => preparation.stop());

    final rows = await h.store.forRun(h.token, run.runId);
    expect(
      [for (final r in rows) (r.displayName, r.lastState)],
      [('had.flac', 'duplicate')],
    );
    expect((await _onlyRun(h)).filesPrepared, 1);
  });
}

void _folderTests() {
  test('the same files met in a folder are a number and no rows', () async {
    final h = await _harness(known: {1, 2});
    final folder = Directory('${h.dir.path}/Music')..createSync();
    await h.manager.addFiles([await h.file('1.flac', '1')]);
    await h.manager.addFolder(
      folder.path,
      FolderWalkResult(
        audioFiles: [
          for (final content in ['1', '22'])
            File('${folder.path}/$content.flac')..writeAsStringSync(content),
        ],
        bytesFound: 3,
        otherFiles: 0,
      ),
      autoImport: false,
    );

    final counted = {
      for (final run in await h.runs.forBinding(h.token))
        run.kind: (
          run.alreadyOnServer,
          (await h.store.forRun(h.token, run.runId)).length,
        ),
    };
    expect(counted, {'files': (null, 1), 'folder': (2, 0)});
  });
}

void _countTests() {
  test('the run counts a skipped file once, whether the server skipped it or '
      'it was never sent', () async {
    final h = await _harness(known: const {});
    for (final run in ['r-1', 'r-2']) {
      await seedUploadRun(
        h.db,
        runId: run,
        bindingToken: h.token,
        state: 'done',
        filesFound: 5,
        filesPrepared: 5,
      );
    }
    await h.store.insertAll(h.token, [
      for (final i in [0, 1, 2])
        newIntent('unsent-$i', batch: 'b-here', index: i, runId: 'r-1'),
      newIntent('sent', batch: 'b-server', index: 0, runId: 'r-1'),
      newIntent('other-run', batch: 'b-other', runId: 'r-2'),
    ], state: .duplicate);
    await h.store.insertAll(h.token, [
      newIntent('track', batch: 'b-server', index: 1, runId: 'r-1'),
    ], state: .imported);
    await h.store.update(h.token, [
      'sent',
      'track',
    ], transferOperationUuid: const Value('op'));

    final skipped = await h.store.skippedUnsentCounts(h.token);
    expect(skipped, {'r-1': 3, 'r-2': 1});

    final overview = UploadsOverview.of(
      availability: UploadsAvailability.available,
      runs: [(await h.runs.find(h.token, 'r-1'))!],
      runCounts: await h.store.runCounts(h.token),
      batches: {
        'b-server': UploadBatch(
          batchUuid: 'b-server',
          label: null,
          createdAt: 1,
          updatedAt: 1,
          itemCount: 2,
          stateCounts: const {},
          tally: const UploadTally(
            imported: 1,
            skipped: 1,
            needReview: 0,
            failed: 0,
            waitingToCheck: 0,
            queued: 0,
            uploading: 0,
            importing: 0,
            cancelled: 0,
            expired: 0,
          ),
        ),
      },
      tallyReads: UploadTallyReads(
        batchRuns: const {'b-server': 'r-1'},
        selfCancelled: const {},
        batchesRead: const {'b-server'},
        skippedUnsent: skipped,
      ),
    );
    expect(
      overview.runs.single.tallyLine,
      '5 files · 1 imported · 4 skipped (already in your library)',
    );
    expect(overview.runs.single.keptCount, 5);
  });

  test('the skipped files are read by their state, not from every row of the '
      'sign-in', () async {
    final recorder = SelectRecorder(capture: true);
    final h = await UploadHarness.create(interceptor: recorder);
    addTearDown(h.dispose);
    recorder.reset();

    await h.store.skippedUnsentCounts(h.token);

    final (:sql, :args) = recorder.statements.singleWhere(
      (s) => s.sql.contains('upload_intents'),
    );
    final plan = await h.db
        .customSelect(
          'EXPLAIN QUERY PLAN $sql',
          variables: [for (final a in args) Variable<Object>(a)],
        )
        .get();
    expect(
      [for (final r in plan) r.read<String>('detail')],
      contains(
        allOf(contains('idx_upload_intents_state'), contains('last_state=?')),
      ),
    );
  });
}

void _refusedTests() {
  group('files the server refused before', () {
    test('each one is left out with the code of its own refusal', () async {
      final h = await _harness(known: const {});
      h.api.onKnownFiles = (files) async => [
        for (final (f, code) in [
          (files[0], 'upload_archive_encrypted'),
          (files[1], 'upload_archive_corrupt'),
        ])
          KnownFile(
            sha256: f.sha256,
            byteLength: f.byteLength,
            status: KnownFileStatus.failedBefore,
            errorCode: code,
          ),
      ];

      final result = await h.manager.addFiles([
        await h.file('z.zip', 'abc'),
        await h.file('a.zip', 'abcd'),
      ]);

      expect(leftOutNotice(leftOut: result.leftOut)!.lines, [
        'z.zip: The ZIP archive is password-protected.',
        'a.zip: The ZIP archive is damaged.',
      ]);
    });
  });
}
