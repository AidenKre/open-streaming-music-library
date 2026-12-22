// A relaunch rebuilds from the intents and the server (status first). A new
// manager over the same database resumes every unfinished intent of the current
// binding: an interrupted PUT asks for the item's status before anything is
// sent (a completed file is never sent again), an interrupted allocation asks
// for the batch first, and rows of an earlier sign-in (a rotated binding) are
// never sent.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart'
    show QueryExecutor, QueryInterceptor, Variable;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/services/feature_providers.dart';
import 'package:frontend/services/uploads/upload_folder_walk.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:frontend/services/uploads/upload_preparation.dart';
import 'package:frontend/services/uploads/upload_run_store.dart';
import 'package:frontend/services/uploads/upload_source.dart';

import '../../helpers/devices.dart';
import '../../helpers/fake_uploads_api.dart';
import '../../helpers/run_async_until.dart';
import '../../helpers/upload_manager_harness.dart';

/// Remembers every state written to a run, so a write that is replaced
/// before anyone reads the table is still seen.
class _RunStateWrites extends QueryInterceptor {
  final written = <Object?>[];

  @override
  Future<int> runUpdate(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    if (statement.contains('"upload_runs"')) {
      written.addAll(args);
    }
    return executor.runUpdate(statement, args);
  }
}

void main() {
  late UploadHarness h;

  setUp(() async {
    h = await UploadHarness.create();
    h.feature = const AdvertisedFeature(
      UploadsFeature(version: 1, limits: UploadLimits(receivesPerDevice: 1)),
      fromCache: false,
    );
  });
  tearDown(() => h.dispose());

  /// The app dies: the old manager is dropped without any clean-up, and a
  /// new one starts on the same database with a fresh fake server view.
  Future<void> relaunch() async {
    final api = FakeUploadsApi(gate: h.gate.gate)
      ..onGetItem = h.api.onGetItem
      ..onGetBatch = h.api.onGetBatch;
    h.api = api;
    if (h.known is ApiServerKnownFiles) {
      h.known = ApiServerKnownFiles(api: api);
    }
    h.manager = h.build();
    h.manager.start();
    await h.pump();
  }

  test('killed mid-transfer, the server finished the file: the relaunch '
      'asks first and sends nothing', () async {
    await h.verify();
    await h.manager.addFiles([await h.file('a.flac', 'abc')]);
    await h.pump();
    expect(h.api.openPuts, hasLength(1));

    h.api.onGetItem = (item) async =>
        UploadItem.fromJson(itemJson(item, state: 'validating'));
    await relaunch();

    expect(h.api.calls, ['getItem u-2']);
    expect(h.api.puts, isEmpty);
    expect((await h.states())['u-2'], 'validating');
  });

  test('killed mid-transfer, the server never finished: the relaunch sends '
      'it again under the same operation id', () async {
    await h.verify();
    await h.manager.addFiles([await h.file('a.flac', 'abc')]);
    await h.pump();
    final op = (await h.intents()).single['transfer_operation_uuid'];

    await relaunch();

    expect(h.api.calls.first, 'getItem u-2');
    expect(h.api.puts, hasLength(1));
    expect((await h.intents()).single['transfer_operation_uuid'], op);
  });

  test('killed during the allocation: the relaunch asks for the batch '
      'before sending it again', () async {
    final asked = Completer<void>();
    h.api.onAllocate = (_) {
      if (!asked.isCompleted) asked.complete();
      return Completer<AllocationResult>().future; // dies
    };
    await h.manager.addFiles([await h.file('a.flac', 'abc')]);
    // Verify without waiting on the old manager: its pass never ends.
    final after = h.gate.probeSequence;
    unawaited(h.gate.gate.startConnection('http://test'));
    (await h.gate.nextProbe(
      after: after,
      url: 'http://test',
    )).respond(h.instanceId);
    await asked.future;
    expect(h.api.calls, ['allocate u-1']);

    h.api.onGetBatch = (b) async => UploadBatch.fromJson(batchJson(b));
    await relaunch();

    expect(h.api.calls.first, 'getBatch u-1');
    expect(h.api.calls.where((c) => c.startsWith('allocate')), isEmpty);
  });

  test('a file that needs reselecting stays so; nothing is sent', () async {
    final a = await h.file('a.flac', 'abc');
    await h.manager.addFiles([a]);
    h.deleteFile(a);
    await h.verify();
    // The transfer's own state write runs detached after the pass.
    await waitForEmission<Map<String, int>>(
      subscribe: (onValue) {
        final sub = h.store.watchStateCounts(h.token).listen(onValue);
        return sub.cancel;
      },
      matches: (c) => c[UploadIntentState.needsReselect] == 1,
    );
    expect((await h.states())['u-2'], UploadIntentState.needsReselect);

    await relaunch();
    expect(h.api.puts, isEmpty);
    expect((await h.states())['u-2'], UploadIntentState.needsReselect);
  });

  test('rows of an earlier sign-in are never sent', () async {
    await h.manager.addFiles([await h.file('a.flac', 'abc')]);
    await h.manager.quiesce();
    await h.binding.rotate(); // logout, then a new sign-in

    await h.verify();
    await relaunch();

    expect(h.api.calls, isEmpty);
    expect((await h.states())['u-2'], 'allocating');
  });

  group('a folder run found preparing on Windows and Linux', () {
    /// The run [runId] once a write to the run rows makes [ok] hold.
    Future<UploadRun> runWhere(String runId, bool Function(UploadRun) ok) =>
        waitForEmission<UploadRun>(
          subscribe: (onValue) {
            final sub = h.runs
                .watchForBinding(h.token)
                .map((runs) => runs.firstWhere((r) => r.runId == runId))
                .listen(onValue);
            return sub.cancel;
          },
          matches: ok,
        );

    test('walks its folder again, reads only the files not hashed yet and '
        'queues no file twice', () async {
      h.feature = const AdvertisedFeature(
        UploadsFeature(
          version: 1,
          limits: UploadLimits(receivesPerDevice: 1, maxFilesPerBatch: 2),
        ),
        fromCache: false,
      );
      h.capabilities = linuxDevice;
      h.known = ApiServerKnownFiles(api: h.api);
      h.shortcut = IntentPreparationShortcut(
        intents: h.store,
        bindingToken: () async => h.token,
      );
      h.reattach = IntentReattachLookup(
        intents: h.store,
        bindingToken: () async => h.token,
      );
      await h.manager.quiesce();
      h.manager = h.build();
      await h.verify();
      final root = Directory('${h.dir.path}/Music')..createSync();
      File write(String name, String content) =>
          File('${root.path}/$name')..writeAsStringSync(content);
      final first = [
        write('a.flac', 'aaa'),
        write('b.flac', 'bbbb'),
        write('c.flac', 'ccccc'),
        write('d.flac', 'dddddd'),
        write('e.flac', ''),
      ];
      // The first launch prepares five files (two stored batches, one empty
      // file left out) and is killed before it ends.
      final added = await h.manager.addFolder(
        root.path,
        FolderWalkResult(audioFiles: first, bytesFound: 18, otherFiles: 0),
        autoImport: false,
      );
      expect(added.batchUuids, hasLength(2));
      final runId = (await h.runs.forBinding(h.token)).single.runId;
      await h.runs.update(h.token, runId, state: UploadRunState.preparing);
      // The first batch was allocated; the second was never sent.
      await h.db.customStatement(
        'UPDATE upload_intents SET last_state = ? WHERE batch_uuid = ?',
        [UploadIntentState.allocated, added.batchUuids.first],
      );
      // Two files the first launch never reached.
      write('f.flac', 'fffffff');
      write('g.flac', 'gggggggg');

      final reading = _ReadingShortcut(h.shortcut);
      h.shortcut = reading;
      await relaunch();
      final run = await runWhere(
        runId,
        (r) => r.state != UploadRunState.preparing,
      );

      expect(reading.read.map((path) => path.split('/').last).toSet(), {
        'f.flac',
        'g.flac',
      });
      expect(reading.read, hasLength(2));
      final perFile = <String, int>{};
      for (final r
          in await h.db
              .customSelect(
                'SELECT source_path FROM upload_intents WHERE run_id = ?',
                variables: [Variable(runId)],
              )
              .get()) {
        final name = (r.data['source_path'] as String).split('/').last;
        perFile[name] = (perFile[name] ?? 0) + 1;
      }
      expect(perFile, {
        'a.flac': 1,
        'b.flac': 1,
        'c.flac': 1,
        'd.flac': 1,
        'f.flac': 1,
        'g.flac': 1,
      });
      expect(run.state, UploadRunState.sending);
      expect(run.filesFound, 7);
      expect(run.filesPrepared, 7);
      expect(run.leftOut, 1);
    });

    /// Completes once the allocation of [batchUuid] is stored as refused
    /// (its files are written rejected by the stop at the limit itself).
    Future<void> batchRejected(String batchUuid) => waitForEmission<bool>(
      subscribe: (onValue) {
        final sub =
            (h.db.select(h.db.durableSubmissions)
                  ..where((t) => t.operationUuid.equals(batchUuid)))
                .watch()
                .map((rows) => rows.any((r) => r.state == 'rejected'))
                .listen(onValue);
        return sub.cancel;
      },
      matches: (refused) => refused,
    );

    /// An allocation handler that answers [answer] and completes [asked]
    /// once the allocation of [batchUuid] was asked for.
    Future<AllocationResult> Function(String) allocationOf(
      String batchUuid,
      Completer<void> asked,
      Completer<AllocationResult> answer,
    ) => (frozenBodyJson) {
      final body = jsonDecode(frozenBodyJson) as Map;
      if (body['batch_uuid'] == batchUuid && !asked.isCompleted) {
        asked.complete();
      }
      return answer.future;
    };

    test(
      'a limit stop during a resume counts only files never prepared',
      () async {
        h.feature = const AdvertisedFeature(
          UploadsFeature(
            version: 1,
            limits: UploadLimits(receivesPerDevice: 1, maxFilesPerBatch: 2),
          ),
          fromCache: false,
        );
        final root = Directory('${h.dir.path}/Music')..createSync();
        final middle = Directory('${root.path}/s1')..createSync();
        final deep = Directory('${middle.path}/s2')..createSync();
        File write(Directory dir, String name, String content) =>
            File('${dir.path}/$name')..writeAsStringSync(content);
        // The walk lists a folder's files before its subfolders': a and b are
        // met first, then c, then the rest.
        final first = [
          write(root, 'a.flac', 'a'),
          write(root, 'b.flac', 'bb'),
          write(deep, 'd.flac', 'ddd'),
          write(deep, 'e.flac', 'eeee'),
          write(deep, 'f.flac', 'fffff'),
          write(deep, 'g.flac', 'gggggg'),
          write(deep, 'h.flac', 'hhhhhhh'),
          write(deep, 'i.flac', 'iiiiiiii'),
        ];
        // The first launch prepares eight files in four batches and is
        // killed before it ends.
        final added = await h.manager.addFolder(
          root.path,
          FolderWalkResult(audioFiles: first, bytesFound: 36, otherFiles: 0),
          autoImport: false,
        );
        expect(added.batchUuids, hasLength(4));
        final runId = (await h.runs.forBinding(h.token)).single.runId;
        expect((await h.runs.find(h.token, runId))!.filesPrepared, 8);
        await h.runs.update(h.token, runId, state: UploadRunState.preparing);
        // Three batches were imported; the last was never sent.
        for (final batch in added.batchUuids.take(3)) {
          await h.db.customStatement(
            'UPDATE upload_intents SET last_state = ? WHERE batch_uuid = ?',
            [ServerItemState.imported, batch],
          );
        }
        // Two files the first launch never reached.
        final c = write(middle, 'c.flac', 'ccccccccc');
        write(deep, 'j.flac', 'jjjjjjjjjj');
        await h.manager.quiesce();
        await h.verify();

        // The relaunch: the last batch's allocation waits for its answer, and
        // the preparation waits at c, after re-meeting a and b.
        final shortcut = _HoldAt(c.path);
        h.shortcut = shortcut;
        final refusal = Completer<AllocationResult>();
        final asked = Completer<void>();
        h.api = FakeUploadsApi(gate: h.gate.gate)
          ..onAllocate = allocationOf(added.batchUuids.last, asked, refusal);
        h.manager = h.build();
        h.manager.start();
        await Future.wait([shortcut.whenReached, asked.future]);
        refusal.completeError(
          apiError(413, storageLimitExceededCode, retryable: false),
        );
        await batchRejected(added.batchUuids.last);
        // The pass that stored the refusal goes on into _stopRunAtLimit, whose
        // first steps (marking the run limited, stopping the preparation) have
        // no signal of their own, and then waits for the held preparation; so
        // a turn of the event queue is the only way to let it get there.
        await pumpEventQueue();
        shortcut.release();
        await runWhere(runId, (r) => r.state == UploadRunState.stoppedAtLimit);

        final run = (await h.runs.find(h.token, runId))!;
        expect(run.filesFound, 10);
        expect(
          run.notSentLimit,
          2 + 2,
          reason: 'the refused batch and the two files never prepared',
        );
      },
    );

    test('a limit stop while the folder is walked again ends the walk; the '
        'pass goes on to its other work at once', () async {
      h.feature = const AdvertisedFeature(
        UploadsFeature(
          version: 1,
          limits: UploadLimits(receivesPerDevice: 1, maxFilesPerBatch: 2),
        ),
        fromCache: false,
      );
      final root = Directory('${h.dir.path}/Music')..createSync();
      File write(String name, String content) =>
          File('${root.path}/$name')..writeAsStringSync(content);
      final a = write('a.flac', 'a');
      final b = write('b.flac', 'bb');
      // The first launch prepared the folder's two files into one stored
      // batch, never sent, and was killed before it ended.
      final added = await h.manager.addFolder(
        root.path,
        FolderWalkResult(audioFiles: [a, b], bytesFound: 3, otherFiles: 0),
        autoImport: false,
      );
      final runId = (await h.runs.forBinding(h.token)).single.runId;
      await h.runs.update(h.token, runId, state: UploadRunState.preparing);
      // Another run's file was allocated and waits to be sent.
      final other = await h.manager.addFiles([await h.file('z.flac', 'zzz')]);
      await h.db.customStatement(
        'UPDATE upload_intents SET last_state = ? WHERE batch_uuid = ?',
        [UploadIntentState.allocated, other.batchUuids.single],
      );
      await h.manager.quiesce();
      await h.verify();

      // The relaunch walks the folder again, one file at a time as the test
      // lets it; the stored batch's allocation waits for its answer.
      final walk = _HeldWalk(root.path, [
        a.path,
        b.path,
        '${root.path}/c.flac',
        '${root.path}/d.flac',
      ]);
      addTearDown(walk.releaseAll);
      final refusal = Completer<AllocationResult>();
      final asked = Completer<void>();
      h.api = FakeUploadsApi(gate: h.gate.gate)
        ..onAllocate = allocationOf(added.batchUuids.single, asked, refusal);
      await IOOverrides.runWithIOOverrides(() async {
        h.manager = h.build();
        h.manager.start();
        await Future.wait([walk.readCount(1), asked.future]);
        refusal.completeError(
          apiError(413, storageLimitExceededCode, retryable: false),
        );
        await batchRejected(added.batchUuids.single);
        // The pass that stored the refusal goes on into _stopRunAtLimit,
        // whose first steps (marking the run limited, stopping the
        // preparation) have no signal of their own, and then waits for the
        // held walk; so a turn of the event queue is the only way to let it
        // get there.
        await pumpEventQueue();
        // The file being read when the limit stop came is let through; no
        // other is.
        walk.releaseOne();
        await Future.any([
          walk.readCount(2),
          runWhere(runId, (r) => r.state == UploadRunState.stoppedAtLimit),
        ]);
        expect(
          walk.read,
          hasLength(1),
          reason: 'the walk ends at its next stop check',
        );
        await h.api.putEntered();
      }, walk);

      final run = (await h.runs.find(h.token, runId))!;
      expect(run.state, UploadRunState.stoppedAtLimit);
      expect(run.filesFound, 2);
      expect(run.notSentLimit, 2, reason: 'the refused batch');
      expect(
        h.api.puts,
        hasLength(1),
        reason: "the other run's allocated file is sent",
      );
    });

    test(
      'the recount writes the run row only once it passes the stored count',
      () async {
        final root = Directory('${h.dir.path}/Music')..createSync();
        final files = [
          for (var i = 0; i < 12; i++)
            File('${root.path}/t$i.flac')..writeAsStringSync('track $i'),
        ];
        await h.manager.addFolder(
          root.path,
          FolderWalkResult(
            audioFiles: files,
            bytesFound: files.fold(0, (n, f) => n + f.lengthSync()),
            otherFiles: 0,
          ),
          autoImport: false,
        );
        final runId = (await h.runs.forBinding(h.token)).single.runId;
        expect((await h.runs.find(h.token, runId))!.filesPrepared, 12);
        await h.runs.update(h.token, runId, state: UploadRunState.preparing);
        await h.db.customStatement(
          'CREATE TEMP TABLE count_writes (n INTEGER)',
        );
        await h.db.customStatement(
          'CREATE TEMP TRIGGER count_written AFTER UPDATE OF files_prepared '
          'ON upload_runs BEGIN INSERT INTO count_writes VALUES (1); END',
        );

        await relaunch();
        final run = await runWhere(
          runId,
          (r) => r.state != UploadRunState.preparing,
        );

        final writes = await h.db
            .customSelect('SELECT count(*) AS n FROM count_writes')
            .getSingle();
        expect(writes.data['n'] as int, lessThanOrEqualTo(2));
        expect(run.filesPrepared, 12);
        expect(run.leftOut, 0);
      },
    );

    test('whose folder was removed waits for the folder', () async {
      h.capabilities = linuxDevice;
      final run = await h.runs.create(
        h.token,
        kind: UploadRunKind.folder,
        label: 'Gone',
        rootPath: '${h.dir.path}/Gone',
        autoImport: false,
        filesFound: 3,
        bytesFound: 30,
      );

      await relaunch();

      expect(
        (await runWhere(
          run.runId,
          (r) => r.state != UploadRunState.preparing,
        )).state,
        UploadRunState.needsFolder,
      );
    });

    test(
      'whose resume throws asks for the folder again and is not active',
      () async {
        h.capabilities = linuxDevice;
        final root = Directory('${h.dir.path}/Music')..createSync();
        File('${root.path}/a.flac').writeAsStringSync('aaa');
        final run = await h.runs.create(
          h.token,
          kind: UploadRunKind.folder,
          label: 'Music',
          rootPath: root.path,
          autoImport: false,
          filesFound: 1,
          bytesFound: 3,
        );
        final shortcut = _ThrowAt(root.path);
        h.shortcut = shortcut;

        await relaunch();
        final ended = await runWhere(
          run.runId,
          (r) => r.state != UploadRunState.preparing,
        );

        expect(shortcut.thrown, isTrue);
        expect(ended.state, UploadRunState.needsFolder);
        expect(await h.runs.anyActive(h.token), isFalse);
      },
    );

    test(
      'whose resume throws while it is being cancelled ends cancelled',
      () async {
        final writes = _RunStateWrites();
        await h.dispose();
        h = await UploadHarness.create(interceptor: writes);
        h.feature = const AdvertisedFeature(
          UploadsFeature(
            version: 1,
            limits: UploadLimits(receivesPerDevice: 1),
          ),
          fromCache: false,
        );
        h.capabilities = linuxDevice;
        final root = Directory('${h.dir.path}/Music')..createSync();
        final a = File('${root.path}/a.flac')..writeAsStringSync('aaa');
        final run = await h.runs.create(
          h.token,
          kind: UploadRunKind.folder,
          label: 'Music',
          rootPath: root.path,
          autoImport: false,
          filesFound: 1,
          bytesFound: 3,
        );
        final shortcut = _HoldAt(a.path, throwOnRelease: true);
        h.shortcut = shortcut;

        await relaunch();
        await shortcut.whenReached;
        final cancelling = h.manager.cancelRun(run.runId);
        shortcut.release();
        await cancelling;

        expect(writes.written, isNot(contains(UploadRunState.needsFolder)));
        expect(
          (await h.runs.find(h.token, run.runId))!.state,
          UploadRunState.cancelled,
        );
      },
    );
  });

  group('a folder run on macOS', () {
    setUp(() => h.capabilities = macDevice);

    Future<String> stateOf(String runId) async =>
        (await h.runs.find(h.token, runId))!.state;

    /// A folder run made by the first launch over [files] (one stored batch
    /// per file); the gate is not verified, so nothing is sent.
    Future<({String runId, List<String> batches, Directory root})> folderRun(
      Map<String, String> files,
    ) async {
      h.feature = const AdvertisedFeature(
        UploadsFeature(
          version: 1,
          limits: UploadLimits(receivesPerDevice: 2, maxFilesPerBatch: 1),
        ),
        fromCache: false,
      );
      final root = Directory('${h.dir.path}/Music')..createSync();
      final walked = [
        for (final MapEntry(key: name, value: content) in files.entries)
          File('${root.path}/$name')..writeAsStringSync(content),
      ];
      final added = await h.manager.addFolder(
        root.path,
        FolderWalkResult(audioFiles: walked, bytesFound: 0, otherFiles: 0),
        autoImport: false,
      );
      final runId = (await h.runs.forBinding(h.token)).single.runId;
      return (runId: runId, batches: added.batchUuids, root: root);
    }

    Future<void> setBatch(String batchUuid, String state) =>
        h.db.customStatement(
          'UPDATE upload_intents SET last_state = ? WHERE batch_uuid = ?',
          [state, batchUuid],
        );

    test(
      'a run preparing, or sending with files that need bytes from here, '
      'waits for its folder; one whose files are on the server goes on',
      () async {
        Future<String> run(String state, List<String> intentStates) async {
          final r = await h.runs.create(
            h.token,
            kind: UploadRunKind.folder,
            label: 'Music',
            rootPath: '${h.dir.path}/Music',
            autoImport: false,
            filesFound: intentStates.length,
          );
          if (state != UploadRunState.preparing) {
            await h.runs.update(h.token, r.runId, state: state);
          }
          for (var i = 0; i < intentStates.length; i++) {
            await h.store.insertAll(h.token, [
              NewUploadIntent(
                itemUuid: '${r.runId}-$i',
                batchUuid: 'b-${r.runId}',
                selectionIndex: i,
                displayName: 'f$i.flac',
                runId: r.runId,
                descriptor: UploadSourceDescriptor(
                  path: '${h.dir.path}/Music/${r.runId}-$i.flac',
                  length: 5,
                  sha256: 'ab' * 32,
                  mtimeMs: null,
                ),
              ),
            ], state: intentStates[i]);
          }
          return r.runId;
        }

        final preparing = await run(UploadRunState.preparing, const []);
        final allocated = await run(UploadRunState.sending, [
          ServerItemState.allocated,
          ServerItemState.imported,
        ]);
        final stored = await run(UploadRunState.sending, [
          UploadIntentState.allocating,
        ]);
        final onServer = await run(UploadRunState.sending, [
          ServerItemState.validating,
          ServerItemState.imported,
        ]);

        await relaunch();

        expect(await stateOf(preparing), UploadRunState.needsFolder);
        expect(await stateOf(allocated), UploadRunState.needsFolder);
        expect(await stateOf(stored), UploadRunState.needsFolder);
        expect(await stateOf(onServer), UploadRunState.sending);
      },
    );

    test('a run waiting for its folder does nothing by itself, across '
        'relaunches', () async {
      final r = await folderRun({'a.flac': 'aaa', 'b.flac': 'bbbb'});
      // The first file was allocated; the second batch was never sent.
      await setBatch(r.batches.first, ServerItemState.allocated);
      final reading = _ReadingShortcut(h.shortcut);
      h.shortcut = reading;
      await h.manager.quiesce();

      Future<void> nothingDone() async {
        expect(await stateOf(r.runId), UploadRunState.needsFolder);
        expect(
          h.api.calls.where(
            (c) => c.startsWith('allocate') || c.startsWith('getItem'),
          ),
          isEmpty,
        );
        expect(h.api.puts, isEmpty);
        expect(h.opened, isEmpty);
        expect(reading.read, isEmpty);
        expect(await h.runs.anyActive(h.token), isFalse);
      }

      await relaunch();
      await h.verify();
      await nothingDone();
      await h.manager.quiesce();
      await relaunch();
      await h.pump();
      await nothingDone();
    });

    test('the same folder, picked through a link, continues the run without '
        'reading a hashed file again and sends the waiting file', () async {
      final r = await folderRun({'a.flac': 'aaa', 'b.flac': 'bbbb'});
      // The first file needs reselecting; the second batch was never sent.
      await setBatch(r.batches.first, UploadIntentState.needsReselect);
      final waitingItem =
          (await h.db
                      .customSelect(
                        'SELECT item_uuid FROM upload_intents '
                        'WHERE batch_uuid = ?',
                        variables: [Variable(r.batches.first)],
                      )
                      .getSingle())
                  .data['item_uuid']
              as String;
      final link = Link('${h.dir.path}/MusicLink')..createSync(r.root.path);
      final reading = _ReadingShortcut(h.shortcut);
      h.shortcut = reading;
      await h.manager.quiesce();
      await relaunch();
      expect(await stateOf(r.runId), UploadRunState.needsFolder);
      await h.verify();

      expect(await h.manager.continueFolderRun(r.runId, link.path), isTrue);
      await h.api.putEntered(itemUuid: waitingItem);

      expect(reading.read, isEmpty);
      expect(h.api.puts.map((put) => put.itemUuid), contains(waitingItem));
      expect(
        (await h.store.find(h.token, waitingItem))!.lastState,
        isNot(UploadIntentState.needsReselect),
      );
      expect(await stateOf(r.runId), UploadRunState.sending);
      final run = (await h.runs.find(h.token, r.runId))!;
      expect(run.filesFound, 2);
      expect(run.filesPrepared, 2);
    });

    test(
      'a different folder answers false and the run keeps waiting',
      () async {
        final r = await folderRun({'a.flac': 'aaa'});
        final other = Directory('${h.dir.path}/Other')..createSync();
        File('${other.path}/a.flac').writeAsStringSync('aaa');
        await h.manager.quiesce();
        await relaunch();
        expect(await stateOf(r.runId), UploadRunState.needsFolder);

        expect(await h.manager.continueFolderRun(r.runId, other.path), isFalse);
        await h.pump();

        expect(await stateOf(r.runId), UploadRunState.needsFolder);
      },
    );

    test('a continue whose walk was stopped changes nothing', () async {
      final r = await folderRun({'a.flac': 'aaa', 'b.flac': 'bbbb'});
      await h.manager.quiesce();
      await relaunch();
      expect(await stateOf(r.runId), UploadRunState.needsFolder);
      Future<int> intents() async =>
          (await h.db
                      .customSelect(
                        'SELECT COUNT(*) AS n FROM upload_intents '
                        'WHERE run_id = ?',
                        variables: [Variable(r.runId)],
                      )
                      .getSingle())
                  .data['n']
              as int;
      final intentsBefore = await intents();
      final before = (await h.runs.find(h.token, r.runId))!;

      expect(
        await h.manager.continueFolderRun(
          r.runId,
          r.root.path,
          stopped: () => true,
        ),
        isFalse,
      );
      await h.pump();

      expect(await stateOf(r.runId), UploadRunState.needsFolder);
      expect(await intents(), intentsBefore);
      final after = (await h.runs.find(h.token, r.runId))!;
      expect(after.filesFound, before.filesFound);
      expect(after.bytesFound, before.bytesFound);
      expect(after.filesPrepared, before.filesPrepared);
      expect(h.api.puts, isEmpty);
    });

    test('a continue tells its progress the audio files found', () async {
      final r = await folderRun({'a.flac': 'aaa', 'b.flac': 'bbbb'});
      await h.manager.quiesce();
      await relaunch();
      expect(await stateOf(r.runId), UploadRunState.needsFolder);
      final told = <int>[];

      expect(
        await h.manager.continueFolderRun(
          r.runId,
          r.root.path,
          onProgress: told.add,
        ),
        isTrue,
      );

      expect(told.last, 2);
    });
  });
}

/// Lists the folder at [root] as [files], and reads each file's length only
/// when the test lets it ([releaseOne]); every other folder is the real one.
final class _HeldWalk extends IOOverrides {
  _HeldWalk(this.root, this.files);
  final String root;
  final List<String> files;

  /// The files whose length the walk asked for, in order.
  final read = <String>[];
  final _held = <Completer<void>>[];
  bool _open = false;

  void releaseOne() => _held.removeAt(0).complete();

  void releaseAll() {
    _open = true;
    for (final c in _held) {
      c.complete();
    }
    _held.clear();
  }

  final _readWaiters = <({int n, Completer<void> done})>[];

  /// Completes once the walk has asked for [n] files' lengths: at once when
  /// it already has.
  Future<void> readCount(int n) {
    final done = Completer<void>();
    _readWaiters.add((n: n, done: done));
    _readMade();
    return done.future;
  }

  void _readMade() => _readWaiters.removeWhere((w) {
    if (read.length < w.n) return false;
    w.done.complete();
    return true;
  });

  Future<int> _length(String path) async {
    read.add(path);
    _readMade();
    if (!_open) {
      final c = Completer<void>();
      _held.add(c);
      await c.future;
    }
    return 1;
  }

  @override
  Directory createDirectory(String path) => path == root
      ? _HeldFolder(path, [for (final f in files) _HeldFile(f, this)])
      : super.createDirectory(path);
}

class _HeldFolder implements Directory {
  _HeldFolder(this.path, this._entries);
  @override
  final String path;
  final List<FileSystemEntity> _entries;

  @override
  Stream<FileSystemEntity> list({
    bool recursive = false,
    bool followLinks = true,
  }) => Stream.fromIterable(_entries);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _HeldFile implements File {
  _HeldFile(this.path, this._walk);
  @override
  final String path;
  final _HeldWalk _walk;

  @override
  Future<FileStat> stat() async {
    await _walk._length(path);
    return FileStat.stat(path);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Wraps a shortcut and records the paths it knows no digest for: the files
/// whose content the preparation then reads.
class _ReadingShortcut implements PreparationShortcut {
  _ReadingShortcut(this._inner);
  final PreparationShortcut _inner;
  final read = <String>[];

  @override
  Future<({String sha256, int length})?> lookup(
    String path,
    int length,
    int? mtimeMs,
  ) async {
    final found = await _inner.lookup(path, length, mtimeMs);
    if (found == null) read.add(path);
    return found;
  }
}

/// A shortcut whose lookup of any file under [root] throws, as a failed
/// database read would.
class _ThrowAt implements PreparationShortcut {
  _ThrowAt(this.root);
  final String root;
  bool thrown = false;

  @override
  Future<({String sha256, int length})?> lookup(
    String path,
    int length,
    int? mtimeMs,
  ) async {
    if (path.startsWith(root)) {
      thrown = true;
      throw StateError('the lookup failed');
    }
    return null;
  }
}

/// No shortcut; the lookup of the file at [path] waits for [release], then
/// throws when [throwOnRelease].
class _HoldAt implements PreparationShortcut {
  _HoldAt(this.path, {this.throwOnRelease = false});
  final String path;
  final bool throwOnRelease;
  final _released = Completer<void>();
  final _reachedSignal = Completer<void>();
  bool reached = false;

  /// Completes once the lookup of [path] has been reached.
  Future<void> get whenReached => _reachedSignal.future;

  void release() => _released.complete();

  @override
  Future<({String sha256, int length})?> lookup(
    String path,
    int length,
    int? mtimeMs,
  ) async {
    if (path == this.path) {
      reached = true;
      if (!_reachedSignal.isCompleted) _reachedSignal.complete();
      await _released.future;
      if (throwOnRelease) throw StateError('the lookup failed');
    }
    return null;
  }
}
