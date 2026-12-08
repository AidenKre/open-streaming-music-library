// A run's states: `preparing` until the hashing has ended, `sending` while an
// intent of the run is unfinished (not ended, not `failed` or `rejected`; files
// held for review keep it `sending`), `done` when none is, and `cancelled` when
// the person cancels it while it is `preparing` or `sending`: nothing more is
// prepared or allocated, the files the server holds whose bytes it has not
// received (queued, uploading, waiting to be picked again) are cancelled
// through the server, and the files whose bytes it has are kept. A `files` run
// found `preparing` when the manager starts is cancelled (its selection was
// held in memory only) and its stored files are sent.
import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show QueryExecutor, QueryInterceptor;
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/dto/known_files_dtos.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/services/background/backoff_schedule.dart';
import 'package:frontend/services/feature_providers.dart';
import 'package:frontend/services/operations/durable_submission.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:frontend/services/uploads/upload_manager.dart';
import 'package:frontend/services/uploads/upload_preparation.dart';
import 'package:frontend/services/uploads/upload_source.dart';
import 'package:frontend/services/uploads/uploads_overview.dart';

import '../../helpers/fake_uploads_api.dart';
import '../../helpers/query_probes.dart';
import '../../helpers/run_async_until.dart';
import '../../helpers/server_binding.dart';
import '../../helpers/upload_intent_record.dart';
import '../../helpers/upload_manager_harness.dart';
import 'controlled_transfer_fixture.dart';

// SHA-256 of "abc".
const _shaAbc =
    'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad';

/// A preparation shortcut that knows the digest of the files it is given,
/// by name, so no file is hashed.
class _ScriptedDigests implements PreparationShortcut {
  const _ScriptedDigests(this.byName);
  final Map<String, ({String sha256, int length})> byName;

  @override
  Future<({String sha256, int length})?> lookup(
    String path,
    int length,
    int? mtimeMs,
  ) async => byName[path.split('/').last];
}

typedef _KnownAnswer = Map<({String sha256, int length}), KnownFileStatus>;

/// A lookup that fails as no preparation expects.
class _ThrowingShortcut implements PreparationShortcut {
  @override
  Future<({String sha256, int length})?> lookup(
    String path,
    int length,
    int? mtimeMs,
  ) => Future.error(StateError('lookup failed'));
}

void main() {
  _archiveChildrenHeldTests();
  _ownHarnessTests();
  group('with a fresh manager', _freshManagerTests);
}

/// The cases that build every harness they use themselves.
void _ownHarnessTests() {
  test('a kill inside Cancel never leaves the run cancelled while files it '
      'reached still wait, and a new manager sends none of them', () async {
    final writes = _FailingWrite();
    final k = await UploadHarness.create(interceptor: writes);
    addTearDown(k.dispose);
    final run = await k.runs.create(
      k.token,
      kind: 'files',
      label: 'Selected files',
      autoImport: false,
      filesFound: 2,
      bytesFound: 6,
    );
    await k.runs.update(k.token, run.runId, state: UploadRunState.sending);
    for (final (n, batch) in [(1, 'b-1'), (2, 'b-2')]) {
      final f = await k.file('$n.flac', 'abc');
      await k.store.insertAll(k.token, [
        NewUploadIntent(
          itemUuid: 'i-$n',
          batchUuid: batch,
          selectionIndex: 0,
          displayName: '$n.flac',
          descriptor: UploadSourceDescriptor(
            path: f.path,
            length: 3,
            sha256: _shaAbc,
            mtimeMs: f.mtimeMs,
          ),
          runId: run.runId,
        ),
      ], state: UploadIntentState.allocating);
    }

    // The app is killed at the write that follows Cancel's first one.
    writes.failAt = 2;
    await expectLater(k.manager.cancelRun(run.runId), throwsA(anything));
    writes.failAt = null;

    Future<(String, Map<String, String>)> stored() async => (
      (await k.runs.find(k.token, run.runId))!.state,
      {
        for (final i in await k.store.forBinding(k.token))
          i.batchUuid: i.lastState,
      },
    );
    final (runAfter, batchesAfter) = await stored();
    // Nothing of the cancel is stored, or all of it is.
    if (runAfter == UploadRunState.cancelled) {
      expect(batchesAfter.values.toSet(), {ServerItemState.cancelled});
    } else {
      expect(runAfter, UploadRunState.sending);
      expect(batchesAfter.values.toSet(), {UploadIntentState.allocating});
    }

    await k.manager.quiesce();
    k.manager = k.build();
    k.manager.start();
    await k.verify();
    await k.pump();

    final (_, batchesSent) = await stored();
    for (final MapEntry(key: batch, value: state) in batchesAfter.entries) {
      if (state != ServerItemState.cancelled) continue;
      expect(k.api.calls, isNot(contains('allocate $batch')));
      expect(batchesSent[batch], ServerItemState.cancelled);
    }
  });

  test('a kill inside Cancel never leaves the upload cancelled while its '
      'queued files still wait to be sent, nor its files cancelling under an '
      'upload that goes on', () async {
    final writes = _FailingWrite();
    final k = await UploadHarness.create(interceptor: writes);
    addTearDown(k.dispose);
    final run = await k.runs.create(
      k.token,
      kind: 'files',
      label: 'Selected files',
      autoImport: false,
      filesFound: 2,
      bytesFound: 6,
    );
    await k.runs.update(k.token, run.runId, state: UploadRunState.sending);
    for (final (n, batch) in [(1, 'b-1'), (2, 'b-2')]) {
      final f = await k.file('$n.flac', 'abc');
      await k.store.insertAll(k.token, [
        NewUploadIntent(
          itemUuid: 'i-$n',
          batchUuid: batch,
          selectionIndex: 0,
          displayName: '$n.flac',
          descriptor: UploadSourceDescriptor(
            path: f.path,
            length: 3,
            sha256: _shaAbc,
            mtimeMs: f.mtimeMs,
          ),
          runId: run.runId,
        ),
      ], state: ServerItemState.allocated);
      await _acceptedAllocation(k, batch);
    }

    // The app is killed at the write that follows Cancel's first one.
    writes.failAt = 2;
    await expectLater(k.manager.cancelRun(run.runId), throwsA(anything));
    writes.failAt = null;

    final runAfter = (await k.runs.find(k.token, run.runId))!.state;
    final statesAfter = await k.states();
    // Nothing of the cancel is stored, or all of it is.
    if (runAfter == UploadRunState.cancelled) {
      expect(statesAfter.values.toSet(), {UploadIntentState.cancelling});
    } else {
      expect(runAfter, UploadRunState.sending);
      expect(statesAfter.values.toSet(), {ServerItemState.allocated});
    }

    await k.manager.quiesce();
    k.manager = k.build();
    k.manager.start();
    await k.verify();
    await k.pump();

    final put = {for (final p in k.api.puts) p.itemUuid};
    for (final MapEntry(key: item, value: state) in statesAfter.entries) {
      if (state != UploadIntentState.cancelling) continue;
      expect(k.api.calls, contains('cancelItem $item'));
      expect(put, isNot(contains(item)));
    }
  });

  test('a Cancel whose write failed leaves the upload going on in the same '
      'manager: its stored batch is still allocated', () async {
    final writes = _FailingWrite();
    final k = await UploadHarness.create(interceptor: writes);
    addTearDown(k.dispose);
    k.offline = true; // no pass writes while Cancel is written
    final run = await k.runs.create(
      k.token,
      kind: UploadRunKind.files,
      label: 'Selected files',
      autoImport: false,
      filesFound: 2,
      bytesFound: 6,
    );
    await k.runs.update(k.token, run.runId, state: UploadRunState.sending);
    for (final (n, batch) in [(1, 'b-1'), (2, 'b-2')]) {
      final f = await k.file('$n.flac', 'abc');
      await k.store.insertAll(k.token, [
        NewUploadIntent(
          itemUuid: 'i-$n',
          batchUuid: batch,
          selectionIndex: 0,
          displayName: '$n.flac',
          descriptor: UploadSourceDescriptor(
            path: f.path,
            length: 3,
            sha256: _shaAbc,
            mtimeMs: f.mtimeMs,
          ),
          runId: run.runId,
        ),
      ], state: UploadIntentState.allocating);
    }

    // The write that follows Cancel's first one fails: nothing is stored.
    writes.failAt = 2;
    await expectLater(k.manager.cancelRun(run.runId), throwsA(anything));
    writes.failAt = null;
    expect(
      (await k.runs.find(k.token, run.runId))!.state,
      UploadRunState.sending,
    );
    expect((await k.states()).values.toSet(), {UploadIntentState.allocating});

    k.offline = false;
    await k.verify();
    k.manager.request('online', bypassBackoff: true);
    await k.manager.idle(waitForPass: true);

    expect(k.api.calls, containsAll(['allocate b-1', 'allocate b-2']));
  });

  test('no file of an upload starts sending between its Cancel and the '
      'cancel\'s write, while its preparation ends its current step', () async {
    final held = _HeldLookup('b.flac');
    final k = await UploadHarness.create(shortcut: held);
    addTearDown(k.dispose);
    k.offline = true;
    final adding = k.manager.addFiles([await k.file('b.flac', 'abcd')]);
    await held.entered;
    final runId = (await k.runs.forBinding(k.token)).single.runId;
    // A file of the same upload the server holds, queued to be sent.
    final f = await k.file('a.flac', 'abc');
    await k.store.insertAll(k.token, [
      NewUploadIntent(
        itemUuid: 'i-1',
        batchUuid: 'b-1',
        selectionIndex: 0,
        displayName: 'a.flac',
        descriptor: UploadSourceDescriptor(
          path: f.path,
          length: 3,
          sha256: _shaAbc,
          mtimeMs: f.mtimeMs,
        ),
        runId: runId,
      ),
    ], state: ServerItemState.allocated);
    await _acceptedAllocation(k, 'b-1');

    final cancelling = k.manager.cancelRun(runId);
    // The connection comes back while the preparation ends its step.
    k.offline = false;
    await k.verify();
    k.manager.request('online', bypassBackoff: true);
    await k.manager.idle(waitForPass: true);
    held.release();
    await cancelling;
    await adding;
    await k.settlePass();

    expect(k.opened, isEmpty);
    expect(k.api.puts, isEmpty);
    expect(k.api.calls, contains('cancelItem i-1'));
  });

  test('a Cancel whose write failed while the upload was being prepared '
      'prepares the rest of its files in the same manager', () async {
    final writes = _FailingRunCancel();
    final held = _HeldLookup('b.flac');
    final k = await UploadHarness.create(interceptor: writes, shortcut: held);
    addTearDown(k.dispose);
    k.offline = true; // no pass writes while Cancel is written
    k.feature = const AdvertisedFeature(
      UploadsFeature(version: 1, limits: UploadLimits(maxFilesPerBatch: 1)),
      fromCache: false,
    );
    final adding = k.manager.addFiles([
      await k.file('a.flac', 'abc'),
      await k.file('b.flac', 'abcd'),
    ]);
    // The first file is prepared; the second one's lookup is outstanding.
    await held.entered;
    final runId = (await k.runs.forBinding(k.token)).single.runId;

    final cancelling = k.manager.cancelRun(runId);
    held.release();
    await expectLater(cancelling, throwsA(anything));
    await adding;

    final intents = await k.store.forBinding(k.token);
    expect([for (final i in intents) i.displayName]..sort(), [
      'a.flac',
      'b.flac',
    ]);
    final run = (await k.runs.find(k.token, runId))!;
    expect(run.filesPrepared, 2);
    expect(run.state, UploadRunState.sending);
  });

  test(
    'a Cancel whose write failed while files were held back for the '
    'server does not leave the resumed preparation marked as waiting',
    () async {
      final writes = _FailingRunCancel();
      final k = await UploadHarness.create(interceptor: writes);
      addTearDown(k.dispose);
      final known = _FailsOnceThenHeld();
      k.known = known;
      await k.manager.quiesce();
      k.manager = k.build();
      k.offline = true; // no pass writes while Cancel is written

      final adding = k.manager.addFiles([await k.file('a.flac', 'abc')]);
      await turnsUntil(
        () => k.manager.preparationsWaitingForServer.value.isNotEmpty,
        reason: 'the failed known-files call marks the run',
      );
      final runId = (await k.runs.forBinding(k.token)).single.runId;
      expect(k.manager.preparationsWaitingForServer.value, {runId});

      // Cancel stops the held preparation; its write fails; a resumed
      // preparation asks the server again and is held on that answer.
      await expectLater(k.manager.cancelRun(runId), throwsA(anything));
      await turnsUntil(
        () => known.secondCallAsked,
        reason: 'the resumed preparation asks the server again',
      );
      expect(k.manager.preparationsWaitingForServer.value, isEmpty);

      known.answer();
      await adding;
      expect(k.manager.preparationsWaitingForServer.value, isEmpty);
    },
  );

  test('cancelling one run of 10 among 300 intents of other runs reads '
      'only its own rows', () async {
    final rows = RowCounter(where: (sql) => sql.contains('upload_intents'));
    final k = await UploadHarness.create(interceptor: rows);
    addTearDown(k.dispose);
    k.offline = true; // no pass reads anything
    final run = await k.runs.create(
      k.token,
      kind: 'files',
      label: 'Selected files',
      autoImport: false,
      filesFound: 10,
      bytesFound: 30,
    );
    await k.runs.update(k.token, run.runId, state: UploadRunState.sending);
    NewUploadIntent intent(String item, String batch, String? runId) =>
        newIntent(
          item,
          batch: batch,
          runId: runId,
          descriptor: UploadSourceDescriptor(
            path: '/music/$item.flac',
            length: 3,
            sha256: _shaAbc,
            mtimeMs: null,
          ),
        );
    await k.store.insertAll(k.token, [
      for (var n = 0; n < 300; n++)
        intent('o-$n', 'ob-${n % 50}', 'r-${n % 5}'),
    ], state: UploadIntentState.allocating);
    await k.store.insertAll(k.token, [
      for (var n = 0; n < 10; n++) intent('i-$n', 'b-$n', run.runId),
    ], state: UploadIntentState.allocating);
    await k.prunePassEnded;

    rows.counting = true;
    await k.manager.cancelRun(run.runId);
    rows.counting = false;

    expect(rows.rows, lessThanOrEqualTo(10));
    expect(
      (await k.runs.find(k.token, run.runId))!.state,
      UploadRunState.cancelled,
    );
  });
}

void _freshManagerTests() {
  late UploadHarness h;
  late ValueNotifier<bool> visible;

  setUp(() async {
    visible = ValueNotifier(false);
    h = await UploadHarness.create(visible: visible);
  });
  tearDown(() => h.dispose());

  group('a folder run', () {
    late Directory music;

    setUp(() {
      music = Directory('${h.dir.path}/Music')..createSync();
      File('${music.path}/a.flac').writeAsStringSync('abc');
      Directory('${music.path}/sub').createSync();
      File('${music.path}/sub/b.mp3').writeAsStringSync('hello');
      File('${music.path}/cover.jpg').writeAsStringSync('x');
    });

    test(
      'Upload creates one folder run from the walk and prepares it',
      () async {
        final walk = await h.manager.walkFolder(music.path);
        expect(walk.audioFiles.length, 2);
        expect(walk.otherFiles, 1);

        final result = await h.manager.addFolder(
          music.path,
          walk,
          autoImport: true,
        );

        final run = (await h.runs.forBinding(h.token)).single;
        expect(run.kind, UploadRunKind.folder);
        expect(run.label, 'Music');
        expect(run.rootPath, music.path);
        expect(run.autoImport, isTrue);
        expect(run.filesFound, 2);
        expect(run.bytesFound, 8);
        expect(run.filesPrepared, 2);
        expect(run.leftOut, 0);
        expect(result.leftOut, isEmpty);
        final stored = await h.db
            .customSelect('SELECT run_id FROM upload_intents')
            .get();
        expect(stored.length, 2);
        expect(stored.map((r) => r.data['run_id']).toSet(), {run.runId});
      },
    );

    test('the files of a walk that recorded their sizes and times are not '
        'opened again before the run is stored', () async {
      final walk = await h.manager.walkFolder(music.path);
      var opened = 0;
      await h.manager.quiesce();
      h.openWalked = (path) {
        opened++;
        return FileUploadSource.open(path);
      };
      h.manager = h.build();
      await h.verify();

      await h.manager.addFolder(music.path, walk, autoImport: false);

      expect(opened, 0);
      final rows = await h.db
          .customSelect(
            'SELECT source_path, source_mtime_ms FROM upload_intents',
          )
          .get();
      expect(rows, hasLength(2));
      for (final row in rows) {
        final path = row.data['source_path'] as String;
        expect(row.data['source_mtime_ms'], walk.audioFileStats[path]!.mtimeMs);
      }
    });

    test(
      'the switch given at Upload is the run\'s, not the setting\'s',
      () async {
        final walk = await h.manager.walkFolder(music.path);

        await h.manager.addFolder(music.path, walk, autoImport: false);

        expect((await h.runs.forBinding(h.token)).single.autoImport, isFalse);
      },
    );

    test(
      'a walked file deleted before Upload is left out as unreadable',
      () async {
        final walk = await h.manager.walkFolder(music.path);
        File('${music.path}/sub/b.mp3').deleteSync();

        final result = await h.manager.addFolder(
          music.path,
          walk,
          autoImport: false,
        );

        final run = (await h.runs.forBinding(h.token)).single;
        expect(run.filesFound, 2);
        expect(run.leftOut, 1);
        expect(run.filesPrepared, 2);
        expect(result.leftOut.map((f) => (f.displayName, f.reason)), [
          ('b.mp3', LeftOutReason.unreadable),
        ]);
        expect((await h.intents()).length, 1);
      },
    );

    test(
      'a folder that cannot be walked throws UploadSourceUnavailable',
      () async {
        await expectLater(
          h.manager.walkFolder('${music.path}/missing'),
          throwsA(isA<UploadSourceUnavailable>()),
        );
      },
    );

    test('a closed manager refuses the folder and writes no run', () async {
      final walk = await h.manager.walkFolder(music.path);
      await h.manager.quiesce();
      var stored = 0;

      await expectLater(
        h.manager.addFolder(
          music.path,
          walk,
          autoImport: false,
          onRunStored: () => stored++,
        ),
        throwsA(isA<UploadsUnavailable>()),
      );
      expect(await h.runs.forBinding(h.token), isEmpty);
      expect(stored, 0);
    });

    test('onRunStored is called once, with the run stored, before its files '
        'are prepared', () async {
      final entered = Completer<void>();
      final answer = Completer<_KnownAnswer>();
      final known = FakeKnownFiles(
        answer: (files) {
          if (entered.isCompleted) return Future.value(const {});
          entered.complete();
          return answer.future;
        },
      );
      await h.manager.quiesce();
      h.known = known;
      h.shortcut = _ScriptedDigests({
        'a.flac': (sha256: _shaAbc, length: 3),
        'b.mp3': (sha256: 'b2' * 32, length: 5),
      });
      h.manager = h.build();
      final walk = await h.manager.walkFolder(music.path);
      var stored = 0;
      var finished = false;

      final adding = h.manager
          .addFolder(
            music.path,
            walk,
            autoImport: false,
            onRunStored: () => stored++,
          )
          .whenComplete(() => finished = true);
      await entered.future;

      expect(stored, 1);
      expect(finished, isFalse);
      final run = (await h.runs.forBinding(h.token)).single;
      expect(run.state, UploadRunState.preparing);

      answer.complete(const {});
      await adding;
      expect(stored, 1);
    });

    test('a continue stopped after its walk and before it writes answers '
        'false and changes nothing', () async {
      final run = await h.runs.create(
        h.token,
        kind: UploadRunKind.folder,
        label: 'Music',
        rootPath: music.path,
        autoImport: false,
        filesFound: 2,
        bytesFound: 8,
      );
      await h.runs.update(
        h.token,
        run.runId,
        state: UploadRunState.needsFolder,
      );
      final before = (await h.runs.find(h.token, run.runId))!;
      Future<int> intents() async =>
          (await h.db
                      .customSelect('SELECT COUNT(*) AS n FROM upload_intents')
                      .getSingle())
                  .data['n']
              as int;
      final intentsBefore = await intents();
      // How many times the walk of this folder asks whether it was stopped.
      var walkAsks = 0;
      await h.manager.walkFolder(
        music.path,
        stopped: () {
          walkAsks++;
          return false;
        },
      );
      // Not stopped through the walk and the check after it; stopped from
      // the next ask on, as a Stop pressed while the runs lock is awaited.
      var asks = 0;

      expect(
        await h.manager.continueFolderRun(
          run.runId,
          music.path,
          stopped: () => ++asks > walkAsks + 1,
        ),
        isFalse,
      );
      await h.pump();

      final after = (await h.runs.find(h.token, run.runId))!;
      expect(after.state, UploadRunState.needsFolder);
      expect(await intents(), intentsBefore);
      expect(after.filesFound, before.filesFound);
      expect(after.bytesFound, before.bytesFound);
      expect(after.filesPrepared, before.filesPrepared);
      expect(h.api.puts, isEmpty);
    });
  });

  group('onRunStored for selected files', () {
    test(
      'is called once when the run is stored, and not when none is made',
      () async {
        var stored = 0;
        await h.manager.addFiles([
          await h.file('a.flac', 'abc'),
        ], onRunStored: () => stored++);
        expect(stored, 1);
        expect(await h.runs.forBinding(h.token), hasLength(1));

        await h.manager.quiesce();
        await expectLater(
          h.manager.addFiles([
            await h.file('b.flac', 'abcd'),
          ], onRunStored: () => stored++),
          throwsA(isA<UploadsUnavailable>()),
        );
        expect(stored, 1);
        expect(await h.runs.forBinding(h.token), hasLength(1));
      },
    );
  });

  Future<String> runState() async =>
      (await h.runs.forBinding(h.token)).single.state;

  Future<String> lastRunState() async =>
      (await h.runs.forBinding(h.token)).last.state;

  void listAs(String itemUuid, String batchUuid, String state) {
    h.api.onListItems = (batch, after) async => UploadItemPage.fromJson({
      'items': [
        if (batch == batchUuid)
          itemJson(itemUuid, batchUuid: batchUuid, state: state),
      ],
      'next_after': null,
    });
  }

  /// Sends one file until the server is validating it.
  Future<void> sendOne(String name, String content, String batch) async {
    await h.manager.addFiles([await h.file(name, content)]);
    await h.pump();
    h.api.openPuts.single.complete(state: 'validating', batchUuid: batch);
    await h.pump();
  }

  test('a preparation that throws still ends its run, and the error reaches '
      'the caller', () async {
    h.shortcut = _ThrowingShortcut();
    await h.manager.quiesce();
    h.manager = h.build();

    await expectLater(
      h.manager.addFiles([await h.file('a.flac', 'abc')]),
      throwsA(isA<StateError>()),
    );

    expect(await runState(), isNot(UploadRunState.preparing));
    expect(await h.runs.anyActive(h.token), isFalse);
  });

  test(
    'a run whose hashing ended with an unfinished file is sending',
    () async {
      // The gate never verifies: the file stays `allocating`.
      await h.manager.addFiles([await h.file('a.flac', 'abc')]);

      expect(await runState(), 'sending');
    },
  );

  test(
    'a sending run is done after the listing that ends its last file',
    () async {
      await h.verify();
      await sendOne('a.flac', 'abc', 'u-1');
      expect(await runState(), 'sending');

      listAs('u-2', 'u-1', ServerItemState.imported);
      visible.value = true;
      await h.pump();

      expect((await h.states())['u-2'], ServerItemState.imported);
      expect(await runState(), 'done');
    },
  );

  test('a run with an item review_ready stays sending', () async {
    await h.verify();
    await sendOne('a.flac', 'abc', 'u-1');

    listAs('u-2', 'u-1', ServerItemState.reviewReady);
    visible.value = true;
    await h.pump();

    expect((await h.states())['u-2'], ServerItemState.reviewReady);
    expect(await runState(), 'sending');
  });

  test('a failed or rejected file does not keep a run sending', () async {
    await h.verify();
    final accept = h.api.onAllocate;
    h.api.onAllocate = (_) async =>
        throw apiError(413, 'upload_limit_exceeded', retryable: false);
    await h.manager.addFiles([await h.file('a.flac', 'abc')]);
    await h.pump();
    expect((await h.states())['u-2'], UploadIntentState.rejected);
    expect(await lastRunState(), 'done');

    h.api.onAllocate = accept;
    // Runs are listed oldest first: the second is the later one.
    h.clock.advance(const Duration(seconds: 1));
    await sendOne('b.flac', 'abcd', 'u-3');
    expect(await lastRunState(), 'sending');
    listAs('u-4', 'u-3', ServerItemState.failed);
    visible.value = true;
    await h.pump();

    expect((await h.states())['u-4'], ServerItemState.failed);
    expect(await lastRunState(), 'done');
  });

  test('after Cancel no more is prepared or allocated, and the file being '
      'sent is cancelled at once and told to the server', () async {
    final lookupTwo = Completer<void>();
    final lookupThree = Completer<void>();
    final second = Completer<_KnownAnswer>();
    final third = Completer<_KnownAnswer>();
    var lookups = 0;
    final known = FakeKnownFiles(
      answer: (files) {
        switch (++lookups) {
          case 2:
            lookupTwo.complete();
            return second.future;
          case 3:
            lookupThree.complete();
            return third.future;
          default:
            return Future.value(const {});
        }
      },
    );
    final api = PublishingUploadsApi(gate: h.gate.gate);
    h.api = api;
    final putOne = Completer<void>();
    final puts = api.received.listen((_) {
      if (!putOne.isCompleted) putOne.complete();
    });
    addTearDown(puts.cancel);
    await h.manager.quiesce();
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
      feature: () async => const AdvertisedFeature(
        UploadsFeature(
          version: 1,
          limits: UploadLimits(receivesPerDevice: 2, maxFilesPerBatch: 1),
        ),
        fromCache: false,
      ),
      isOffline: () => h.offline,
      runs: h.runs,
      importWithoutReview: () => false,
      unfinishedDeletionJobs: () async => null,
      shortcut: _ScriptedDigests({
        'a.flac': (sha256: _shaAbc, length: 3),
        'b.flac': (sha256: 'b2' * 32, length: 4),
        'c.flac': (sha256: 'c3' * 32, length: 5),
      }),
      known: known,
      newUuid: () => 'u-${++n}',
      timer: h.timers.call,
      passBackoff: BackoffSchedule(jitter: 0),
      transferBackoff: BackoffSchedule(jitter: 0),
      openSource: h.openSource,
    );
    await verifyGate(h.gate, url: 'http://test', instanceId: h.instanceId);

    final adding = h.manager.addFiles([
      await h.file('a.flac', 'abc'),
      await h.file('b.flac', 'abcd'),
      await h.file('c.flac', 'abcde'),
    ]);
    // The first file is allocated and being sent; the second is hashed.
    await lookupTwo.future;
    await putOne.future;
    // The second file's batch is stored while nothing can be allocated.
    h.offline = true;
    second.complete(const {});
    await lookupThree.future;
    await h.manager.idle();
    final runId = (await h.runs.forBinding(h.token)).single.runId;

    final cancelling = h.manager.cancelRun(runId);
    third.complete(const {});
    await cancelling;
    await adding;
    expect((await h.states())['u-2'], UploadIntentState.cancelling);
    final put = h.api.puts.single;
    expect(put.itemUuid, 'u-2');
    expect(put.aborted, isTrue);
    h.offline = false;
    h.manager.request('online', bypassBackoff: true);
    await h.manager.idle();

    expect(await runState(), 'cancelled');
    expect(
      [
        for (final c in h.api.calls)
          if (c.startsWith('allocate')) c,
      ],
      ['allocate u-1'],
    );
    // The third file was never queued; the stored second one is not sent.
    expect(await h.states(), {
      'u-2': ServerItemState.cancelled,
      'u-5': ServerItemState.cancelled,
    });
    expect(h.api.calls, contains('cancelItem u-2'));
  });

  test('Try again on a batch sends only the failed imports the server may '
      'retry, and counts only those', () async {
    await h.verify();
    await h.manager.addFiles([
      await h.file('a.flac', 'abc'),
      await h.file('b.flac', 'abcd'),
    ]);
    await h.pump();
    while (h.api.openPuts.isNotEmpty) {
      h.api.openPuts.first.complete(state: 'review_ready');
      await h.pump();
    }
    final rows = await h.store.forBinding(h.token);
    final batch = rows.first.batchUuid;
    expect({for (final r in rows) r.batchUuid}, {batch});
    final byName = {for (final r in rows) r.displayName: r.itemUuid};
    Map<String, dynamic> failedImport(
      String item, {
      required String code,
      required bool retryable,
    }) => itemJson(
      item,
      batchUuid: batch,
      state: 'review_ready',
      reviewVersion: 3,
      holdReason: 'import_failed',
      error: {'code': code, 'retryable': retryable},
    );
    h.api.onListItems = (b, after) async => UploadItemPage.fromJson({
      'items': [
        failedImport(byName['a.flac']!, code: 'import_failed', retryable: true),
        failedImport(
          byName['b.flac']!,
          code: 'permission_refused',
          retryable: false,
        ),
      ],
      'next_after': null,
    });
    // The server counts the one failed import it may retry.
    h.api.onListBatches = (after) async => UploadBatchPage.fromJson({
      'batches': [batchJson(batch, importFailed: 1)],
      'next_after': null,
    });
    visible.value = true;
    await h.pump();
    final before = h.api.calls.length;

    final sent = await h.manager.retryFailedImports(batchUuid: batch);
    await h.settlePass();

    expect(sent.sent, 1);
    expect(
      [
        for (final c in h.api.calls.skip(before))
          if (c.startsWith('commit ')) c,
      ],
      ['commit ${byName['a.flac']}'],
    );
  });

  test('Cancel on an upload keeps a file the server received while the '
      'device still read it as uploading; a file cancelled by itself is still '
      'cancelled', () async {
    await h.verify();
    h.offline = true; // the press is made offline and told on reconnect
    final run = await h.runs.create(
      h.token,
      kind: UploadRunKind.files,
      label: 'Two files',
      autoImport: false,
      filesFound: 2,
      bytesFound: 6,
    );
    await h.runs.update(h.token, run.runId, state: UploadRunState.sending);
    await h.store.insertAll(h.token, [
      newIntent('i-1', runId: run.runId),
      newIntent('i-2', index: 1, runId: run.runId),
    ], state: UploadIntentState.transferring);
    await _acceptedAllocation(h, 'b-1');
    await h.manager.cancel('i-2');
    await h.manager.cancelRun(run.runId);
    expect((await h.states()).values.toSet(), {UploadIntentState.cancelling});

    // Both files' bytes arrived; the answers to their PUTs were lost.
    h.api.onGetItem = (item) async =>
        UploadItem.fromJson(itemJson(item, state: ServerItemState.validating));
    h.offline = false;
    h.manager.request('online', bypassBackoff: true);
    await h.manager.idle(waitForPass: true);

    expect(h.api.calls, isNot(contains('cancelItem i-1')));
    expect(h.api.calls, contains('cancelItem i-2'));
    expect(await h.states(), {
      'i-1': ServerItemState.validating,
      'i-2': ServerItemState.cancelled,
    });
  });

  test(
    'Cancel on an upload keeps an archive the server already unpacked',
    () async {
      await h.verify();
      h.offline = true;
      final run = await h.runs.create(
        h.token,
        kind: UploadRunKind.files,
        label: 'One archive',
        autoImport: false,
        filesFound: 1,
        bytesFound: 3,
      );
      await h.runs.update(h.token, run.runId, state: UploadRunState.sending);
      await h.store.insertAll(h.token, [
        newIntent('z-1', runId: run.runId),
      ], state: UploadIntentState.transferring);
      await _acceptedAllocation(h, 'b-1');
      await h.manager.cancelRun(run.runId);
      expect((await h.states())['z-1'], UploadIntentState.cancelling);

      h.api.onGetItem = (item) async =>
          UploadItem.fromJson(itemJson(item, state: ServerItemState.expanded));
      h.offline = false;
      h.manager.request('online', bypassBackoff: true);
      await h.manager.idle(waitForPass: true);

      expect(h.api.calls, isNot(contains('cancelItem z-1')));
      expect((await h.states())['z-1'], ServerItemState.expanded);
    },
  );

  test('Cancel of a sending run whose last file is being checked changes '
      'nothing', () async {
    h.offline = true; // no pass settles the run before the press
    final run = await h.runs.create(
      h.token,
      kind: UploadRunKind.files,
      label: 'One file',
      autoImport: false,
      filesFound: 1,
      bytesFound: 3,
    );
    await h.runs.update(h.token, run.runId, state: UploadRunState.sending);
    await h.store.insertAll(h.token, [
      newIntent('i-1', runId: run.runId),
    ], state: ServerItemState.validating);
    final before = (await h.runs.find(h.token, run.runId))!;
    h.clock.advance(const Duration(seconds: 1));

    await h.manager.cancelRun(run.runId);

    final after = (await h.runs.find(h.token, run.runId))!;
    expect(after.state, UploadRunState.sending);
    expect(after.updatedAt, before.updatedAt);
    expect((await h.states())['i-1'], ServerItemState.validating);
    expect(h.api.calls, isEmpty);
  });

  test('Cancel of a done run does nothing', () async {
    // An empty file is left out: the run has no file to send.
    await h.manager.addFiles([await h.file('a.flac', '')]);
    final before = (await h.runs.forBinding(h.token)).single;
    expect(before.state, 'done');
    h.clock.advance(const Duration(seconds: 1));

    await h.manager.cancelRun(before.runId);

    final after = (await h.runs.forBinding(h.token)).single;
    expect(after.state, 'done');
    expect(after.updatedAt, before.updatedAt);
  });

  test('Cancel that reaches a sending run with nothing left to send writes '
      'nothing and asks nothing of the server', () async {
    h.offline = true; // no pass settles the run before the press
    final run = await h.runs.create(
      h.token,
      kind: UploadRunKind.files,
      label: 'Two files',
      autoImport: false,
      filesFound: 2,
      bytesFound: 6,
    );
    await h.runs.update(h.token, run.runId, state: UploadRunState.sending);
    NewUploadIntent intent(String item) => newIntent(
      item,
      runId: run.runId,
      descriptor: UploadSourceDescriptor(
        path: '/music/$item.flac',
        length: 3,
        sha256: _shaAbc,
        mtimeMs: null,
      ),
    );
    await h.store.insertAll(h.token, [
      intent('i-1'),
    ], state: ServerItemState.reviewReady);
    await h.store.insertAll(h.token, [
      intent('i-2'),
    ], state: ServerItemState.imported);
    final before = (await h.runs.find(h.token, run.runId))!;
    final statesBefore = await h.states();
    h.clock.advance(const Duration(seconds: 1));

    await h.manager.cancelRun(run.runId);

    final after = (await h.runs.find(h.token, run.runId))!;
    expect(after.state, UploadRunState.sending);
    expect(after.updatedAt, before.updatedAt);
    expect(await h.states(), statesBefore);
    expect(h.api.calls, isEmpty);
  });

  test('Cancel of a sending run with one file left to send, the others on '
      'the server, cancels the run and marks that file Cancelling', () async {
    h.offline = true; // no pass settles the run before the press
    final run = await h.runs.create(
      h.token,
      kind: UploadRunKind.files,
      label: 'Five files',
      autoImport: false,
      filesFound: 5,
      bytesFound: 15,
    );
    await h.runs.update(h.token, run.runId, state: UploadRunState.sending);
    NewUploadIntent intent(String item) => NewUploadIntent(
      itemUuid: item,
      batchUuid: 'b-1',
      selectionIndex: 0,
      displayName: '$item.flac',
      descriptor: UploadSourceDescriptor(
        path: '/music/$item.flac',
        length: 3,
        sha256: _shaAbc,
        mtimeMs: null,
      ),
      runId: run.runId,
    );
    await h.store.insertAll(h.token, [
      intent('i-1'),
    ], state: ServerItemState.allocated);
    await h.store.insertAll(h.token, [
      for (final n in [2, 3, 4, 5]) intent('i-$n'),
    ], state: ServerItemState.imported);
    final statesBefore = await h.states();

    await h.manager.cancelRun(run.runId);

    final after = (await h.runs.find(h.token, run.runId))!;
    expect(after.state, UploadRunState.cancelled);
    expect(await h.states(), {
      ...statesBefore,
      'i-1': UploadIntentState.cancelling,
    });
    expect(h.api.calls, isEmpty);
  });

  test('Cancel on a needs_folder run ends its never-sent files cancelled, '
      'marks its allocated file Cancelling and the run cancelled', () async {
    h.offline = true; // no pass runs until the end
    final run = await h.runs.create(
      h.token,
      kind: UploadRunKind.folder,
      label: 'Music',
      rootPath: '/gone/Music',
      autoImport: false,
      filesFound: 3,
      bytesFound: 9,
    );
    await h.runs.update(h.token, run.runId, state: UploadRunState.needsFolder);
    NewUploadIntent intent(String item, String batch) => NewUploadIntent(
      itemUuid: item,
      batchUuid: batch,
      selectionIndex: 0,
      displayName: '$item.flac',
      descriptor: UploadSourceDescriptor(
        path: '/gone/Music/$item.flac',
        length: 3,
        sha256: _shaAbc,
        mtimeMs: null,
      ),
      runId: run.runId,
    );
    // b-1 was stored and never sent; one of its files the person already
    // cancelled. b-2 was allocated before the restart.
    await h.store.insertAll(h.token, [
      intent('i-1', 'b-1'),
      intent('i-2', 'b-1'),
    ], state: UploadIntentState.allocating);
    await h.store.insertAll(h.token, [
      intent('i-3', 'b-2'),
    ], state: UploadIntentState.allocated);
    await DurableSubmission(
      db: h.db,
      binding: h.binding,
      clock: h.clock,
    ).prepare(
      kind: 'upload_allocation',
      operationUuid: 'b-1',
      frozenBodyJson: '{}',
      bindingToken: h.token,
    );
    await _acceptedAllocation(h, 'b-2');
    await h.manager.cancel('i-2');
    expect((await h.states())['i-2'], UploadIntentState.cancelling);

    await h.manager.cancelRun(run.runId);

    expect(
      (await h.runs.find(h.token, run.runId))!.state,
      UploadRunState.cancelled,
    );
    expect(await h.states(), {
      'i-1': ServerItemState.cancelled,
      'i-2': ServerItemState.cancelled,
      'i-3': UploadIntentState.cancelling,
    });
    expect([
      for (final s in await h.submissions()) s['operation_uuid'],
    ], isNot(contains('b-1')));

    // The never-sent files ended here: nothing was asked of the server.
    expect(h.api.calls, isEmpty);
  });

  test('Cancel on a sending upload marks its queued and uploading files '
      'Cancelling in the same write, tells the server once it can be '
      'reached, and keeps every file that finished uploading', () async {
    await h.verify();
    h.offline = true;
    final run = await h.runs.create(
      h.token,
      kind: UploadRunKind.files,
      label: 'Nine files',
      autoImport: false,
      filesFound: 9,
      bytesFound: 27,
    );
    await h.runs.update(h.token, run.runId, state: UploadRunState.sending);
    const rowStates = {
      'i-1': ServerItemState.allocated,
      'i-2': UploadIntentState.transferring,
      'i-3': ServerItemState.receiving,
      'i-4': UploadIntentState.needsReselect,
      'i-5': UploadIntentState.sourceChanged,
      'i-6': ServerItemState.validating,
      'i-7': ServerItemState.reviewReady,
      'i-8': ServerItemState.failed,
      'i-9': ServerItemState.imported,
    };
    for (final MapEntry(key: item, value: state) in rowStates.entries) {
      await h.store.insertAll(h.token, [
        newIntent(item, runId: run.runId),
      ], state: state);
    }
    await _acceptedAllocation(h, 'b-1');

    await h.manager.cancelRun(run.runId);

    expect(
      (await h.runs.find(h.token, run.runId))!.state,
      UploadRunState.cancelled,
    );
    const moved = ['i-1', 'i-2', 'i-3', 'i-4', 'i-5'];
    const kept = ['i-6', 'i-7', 'i-8', 'i-9'];
    final states = await h.states();
    for (final item in moved) {
      expect(states[item], UploadIntentState.cancelling, reason: item);
    }
    for (final item in kept) {
      expect(states[item], rowStates[item], reason: item);
    }
    expect(h.api.calls, isEmpty);

    h.offline = false;
    h.manager.request('online', bypassBackoff: true);
    await h.manager.idle();

    final cancels = [
      for (final c in h.api.calls)
        if (c.startsWith('cancelItem')) c,
    ]..sort();
    expect(cancels, [for (final item in moved) 'cancelItem $item']);
    final sent = await h.states();
    for (final item in moved) {
      expect(sent[item], ServerItemState.cancelled, reason: item);
    }
  });

  test('online, Cancel on an upload sends the cancel of its queued file '
      'without waiting for another request', () async {
    await h.verify();
    final run = await h.runs.create(
      h.token,
      kind: UploadRunKind.files,
      label: 'Two files',
      autoImport: false,
      filesFound: 2,
      bytesFound: 6,
    );
    await h.runs.update(h.token, run.runId, state: UploadRunState.sending);
    await h.store.insertAll(h.token, [
      newIntent('i-1', runId: run.runId),
    ], state: ServerItemState.allocated);
    await h.store.insertAll(h.token, [
      newIntent('i-2', runId: run.runId),
    ], state: ServerItemState.imported);
    await _acceptedAllocation(h, 'b-1');

    await h.manager.cancelRun(run.runId);
    await h.manager.idle();

    expect(h.api.calls, contains('cancelItem i-1'));
    expect((await h.states())['i-1'], ServerItemState.cancelled);
    expect([for (final p in h.api.puts) p.itemUuid], isNot(contains('i-1')));
  });

  test('a file of an upload whose allocation was already sent is cancelled '
      'through the server, not dropped', () async {
    h.offline = true;
    final run = await h.runs.create(
      h.token,
      kind: UploadRunKind.files,
      label: 'Three files',
      autoImport: false,
      filesFound: 3,
      bytesFound: 9,
    );
    await h.runs.update(h.token, run.runId, state: UploadRunState.sending);
    await h.store.insertAll(h.token, [
      newIntent('i-1', batch: 'b-1', runId: run.runId),
      newIntent('i-2', index: 1, batch: 'b-1', runId: run.runId),
      newIntent('i-3', batch: 'b-2', runId: run.runId),
    ], state: UploadIntentState.allocating);
    await DurableSubmission(
      db: h.db,
      binding: h.binding,
      clock: h.clock,
    ).prepare(
      kind: 'upload_allocation',
      operationUuid: 'b-1',
      frozenBodyJson: '{}',
      bindingToken: h.token,
    );
    await h.db.customStatement(
      "UPDATE durable_submissions SET state = 'sent' "
      "WHERE operation_uuid = 'b-1'",
    );

    await h.manager.cancelRun(run.runId);

    final states = await h.states();
    expect(states['i-1'], UploadIntentState.cancelling);
    expect(states['i-2'], UploadIntentState.cancelling);
    expect(states['i-3'], ServerItemState.cancelled);
    expect([
      for (final s in await h.submissions()) s['operation_uuid'],
    ], contains('b-1'));
  });

  test('a stored batch never sent is not allocated after its run is '
      'cancelled, nor after a restart', () async {
    await h.verify();
    h.offline = true; // the batch is stored and nothing can be sent
    final result = await h.manager.addFiles([await h.file('a.flac', 'abc')]);
    final runId = (await h.runs.forBinding(h.token)).single.runId;
    expect(result.batchUuids, hasLength(1));

    await h.manager.cancelRun(runId);
    h.offline = false;
    h.manager.request('online', bypassBackoff: true);
    await h.pump();

    List<String> allocations() => [
      for (final c in h.api.calls)
        if (c.startsWith('allocate')) c,
    ];
    expect(allocations(), isEmpty);
    expect(await runState(), 'cancelled');

    await h.manager.quiesce();
    h.manager = h.build();
    h.manager.start();
    await h.pump();

    expect(allocations(), isEmpty);
    expect((await h.states()).values.toSet(), {ServerItemState.cancelled});
  });

  test('a files run found preparing when the manager starts goes on sending '
      'its stored files, and its line offers Cancel', () async {
    final f = await h.file('a.flac', 'abc');
    final run = await h.runs.create(
      h.token,
      kind: 'files',
      label: 'Selected files',
      autoImport: false,
      filesFound: 2,
      bytesFound: 7,
    );
    await h.store.insertAll(h.token, [
      NewUploadIntent(
        itemUuid: 'i-1',
        batchUuid: 'b-1',
        selectionIndex: 0,
        displayName: 'a.flac',
        descriptor: UploadSourceDescriptor(
          path: f.path,
          length: 3,
          sha256: _shaAbc,
          mtimeMs: f.mtimeMs,
        ),
        runId: run.runId,
      ),
    ], state: UploadIntentState.allocating);

    h.manager.start();
    await h.verify();
    await h.pump();

    expect(await runState(), 'sending');
    expect(h.api.calls, contains('allocate b-1'));
    expect(h.api.openPuts.single.itemUuid, 'i-1');
  });

  test('a files run found preparing whose stored files have all ended is '
      'done', () async {
    final f = await h.file('a.flac', 'abc');
    final run = await h.runs.create(
      h.token,
      kind: 'files',
      label: 'Selected files',
      autoImport: false,
      filesFound: 2,
      bytesFound: 7,
    );
    await h.store.insertAll(h.token, [
      NewUploadIntent(
        itemUuid: 'i-1',
        batchUuid: 'b-1',
        selectionIndex: 0,
        displayName: 'a.flac',
        descriptor: UploadSourceDescriptor(
          path: f.path,
          length: 3,
          sha256: _shaAbc,
          mtimeMs: f.mtimeMs,
        ),
        runId: run.runId,
      ),
    ], state: ServerItemState.imported);

    h.manager.start();
    await h.verify();
    await h.pump();

    expect(await runState(), 'done');
    expect([
      for (final c in h.api.calls)
        if (c.startsWith('allocate')) c,
    ], isEmpty);
  });
}

/// A Retry the server refuses because files of the failed archive are still
/// held there.
void _archiveChildrenHeldTests() {
  group('a Retry refused for held archive files', () {
    late UploadHarness h;

    setUp(() async {
      h = await UploadHarness.create(visible: ValueNotifier(false));
      h.feature = const AdvertisedFeature(
        UploadsFeature(version: 1, limits: UploadLimits(receivesPerDevice: 1)),
        fromCache: false,
      );
      await h.verify();
      await h.manager.addFiles([await h.file('a.flac', 'abc')]);
      await h.pump();
      h.api.openPuts.single.complete(state: 'failed', batchUuid: 'u-1');
      await h.pump();
    });
    tearDown(() => h.dispose());

    test('is its own outcome, not the general one', () async {
      h.api.onGetItem = (item) async => UploadItem.fromJson(
        itemJson(
          item,
          batchUuid: 'u-1',
          state: 'failed',
          reviewVersion: 3,
          error: {'code': 'upload_archive_corrupt', 'retryable': false},
        ),
      );
      h.api.onRetry = (_, _) async =>
          throw apiError(409, 'upload_archive_children_held', retryable: false);

      expect(await h.manager.retry('u-2'), RetryOutcome.archiveChildrenHeld);
      // The row keeps the reason, which is not one the server retries.
      final row = await h.store.find(h.token, 'u-2');
      expect(row?.lastState, 'failed');
      expect(row?.lastErrorCode, 'upload_archive_children_held');

      h.api.onRetry = (_, _) async =>
          throw apiError(409, 'upload_item_not_retryable', retryable: false);
      expect(await h.manager.retry('u-2'), RetryOutcome.notRetryable);
    });

    test(
      'records that the item is not retryable, though the server flagged '
      'it retryable, so the row offers no Retry and still offers Cancel',
      () async {
        final failed = UploadItem.fromJson(
          itemJson(
            'u-2',
            batchUuid: 'u-1',
            state: 'failed',
            reviewVersion: 3,
            error: {'code': 'upload_archive_corrupt', 'retryable': true},
          ),
        );
        h.api.onGetItem = (_) async => failed;
        // The poll's flag, as the row holds it before the Retry is pressed.
        await h.store.storeRetryable(h.token, [failed]);
        expect(
          (await h.store.find(h.token, 'u-2'))?.lastErrorRetryable,
          isTrue,
        );
        h.api.onRetry = (_, _) async => throw apiError(
          409,
          'upload_archive_children_held',
          retryable: false,
        );

        expect(await h.manager.retry('u-2'), RetryOutcome.archiveChildrenHeld);

        final row = await h.store.find(h.token, 'u-2');
        expect(row?.lastState, 'failed');
        expect(row?.lastErrorCode, 'upload_archive_children_held');
        expect(row?.lastErrorRetryable, isFalse);
        final shown = overviewOfIntents(
          intents: [row!],
          progress: const {},
          availability: UploadsAvailability.available,
        ).rows.single;
        expect(shown.offersRetry, isFalse);
        expect(shown.canCancel, isTrue);
      },
    );

    test('keeps no Retry when the batch is listed again with the server\'s '
        'retryable flag', () async {
      final failed = UploadItem.fromJson(
        itemJson(
          'u-2',
          batchUuid: 'u-1',
          state: 'failed',
          reviewVersion: 3,
          error: {'code': 'upload_archive_corrupt', 'retryable': true},
        ),
      );
      h.api.onGetItem = (_) async => failed;
      await h.store.storeRetryable(h.token, [failed]);
      h.api.onRetry = (_, _) async =>
          throw apiError(409, 'upload_archive_children_held', retryable: false);
      expect(await h.manager.retry('u-2'), RetryOutcome.archiveChildrenHeld);

      await h.store.storeRetryable(h.token, [failed]);

      final row = await h.store.find(h.token, 'u-2');
      expect(row?.lastErrorRetryable, isFalse);
      expect(
        overviewOfIntents(
          intents: [row!],
          progress: const {},
          availability: UploadsAvailability.available,
        ).rows.single.offersRetry,
        isFalse,
      );
    });

    test('does not write its reason over an item the re-read found '
        'cancelled elsewhere', () async {
      var reads = 0;
      h.api.onGetItem = (item) async {
        // The first read is the failed item the Retry was made for; the
        // re-read after the refusal finds it cancelled by another device.
        final first = ++reads == 1;
        return UploadItem.fromJson(
          itemJson(
            item,
            batchUuid: 'u-1',
            state: first ? 'failed' : 'cancelled',
            reviewVersion: 3,
            error: first
                ? {'code': 'upload_archive_corrupt', 'retryable': false}
                : null,
          ),
        );
      };
      h.api.onRetry = (_, _) async =>
          throw apiError(409, 'upload_archive_children_held', retryable: false);

      expect(await h.manager.retry('u-2'), RetryOutcome.archiveChildrenHeld);
      expect(reads, 2);
      final row = await h.store.find(h.token, 'u-2');
      expect(row?.lastState, 'cancelled');
      expect(row?.lastErrorCode, isNull);
    });
  });
}

/// Stores [batch]'s allocation as the server accepted it, as it is for a
/// batch whose files the server holds.
Future<void> _acceptedAllocation(UploadHarness h, String batch) async {
  await DurableSubmission(db: h.db, binding: h.binding, clock: h.clock).prepare(
    kind: 'upload_allocation',
    operationUuid: batch,
    frozenBodyJson: '{}',
    bindingToken: h.token,
  );
  await h.db.customStatement(
    "UPDATE durable_submissions SET state = 'accepted' "
    "WHERE operation_uuid = '$batch'",
  );
}

/// A preparation shortcut that holds the lookup of the file [name] until
/// [release], as a slow local step would; every file is then hashed.
class _HeldLookup implements PreparationShortcut {
  _HeldLookup(this.name);
  final String name;
  final _entered = Completer<void>();
  final _released = Completer<void>();

  /// Completes when the held file's lookup has begun.
  Future<void> get entered => _entered.future;

  void release() => _released.complete();

  @override
  Future<({String sha256, int length})?> lookup(
    String path,
    int length,
    int? mtimeMs,
  ) async {
    if (path.split('/').last != name) return null;
    if (!_entered.isCompleted) _entered.complete();
    await _released.future;
    return null;
  }
}

/// A known-files lookup whose first call throws (the server could not be
/// asked) and whose second is held until [answer]; later calls know nothing.
class _FailsOnceThenHeld implements ServerKnownFiles {
  int _calls = 0;
  final _answer = Completer<void>();

  bool get secondCallAsked => _calls >= 2;

  void answer() => _answer.complete();

  @override
  Future<_KnownAnswer> lookup(List<({String sha256, int length})> files) async {
    if (++_calls == 1) throw StateError('server not reached');
    if (_calls == 2) await _answer.future;
    return const {};
  }
}

/// Throws once, at the write that sets a run `cancelled`, as a database
/// that fails there would.
class _FailingRunCancel extends QueryInterceptor {
  bool _armed = true;

  @override
  Future<int> runUpdate(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    if (_armed &&
        statement.contains('upload_runs') &&
        args.contains(UploadRunState.cancelled)) {
      _armed = false;
      throw StateError('write failed');
    }
    return super.runUpdate(executor, statement, args);
  }
}

/// Throws at the [failAt]th write (counted from when it is set) that reaches
/// SQLite, as a kill there would leave the database.
class _FailingWrite extends QueryInterceptor {
  int? _failAt;
  int _seen = 0;

  set failAt(int? n) {
    _failAt = n;
    _seen = 0;
  }

  void _count() {
    if (_failAt == null) return;
    if (++_seen == _failAt) throw StateError('killed');
  }

  @override
  Future<int> runUpdate(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    _count();
    return super.runUpdate(executor, statement, args);
  }
}
