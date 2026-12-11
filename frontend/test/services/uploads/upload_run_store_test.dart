// The upload runs: every write asserts the binding inside its transaction,
// every read is for one binding, and a count that was never written is unknown
// (null), never 0. Rows are also read through raw SQL, independently of the
// store's read path.
import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart' hide UploadRun;
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/uploads/upload_run_store.dart';

import '../../helpers/fake_clock.dart';
import '../../helpers/query_probes.dart';
import '../../helpers/run_async_until.dart';
import '../../helpers/server_binding.dart';
import '../../helpers/test_database.dart';

void main() {
  late AppDatabase db;
  late ServerBindingRepository binding;
  late FakeClock clock;
  late UploadRunStore store;
  late String token;

  Future<List<Map<String, Object?>>> rawRuns() async => [
    for (final r in await db.customSelect('SELECT * FROM upload_runs').get())
      r.data,
  ];

  setUp(() async {
    db = testDatabase();
    binding = ServerBindingRepository(db);
    clock = FakeClock(startUtcMs: 5000);
    token = await seedTestBinding(db, reconciled: true);
    store = UploadRunStore(db: db, binding: binding, clock: clock);
  });

  group('a stale binding', () {
    test(
      'create under a token from before a reset throws and writes nothing',
      () async {
        await binding.rotate();

        await expectLater(
          store.create(
            token,
            kind: 'files',
            label: 'Selected files',
            autoImport: false,
          ),
          throwsA(isA<BindingFencedException>()),
        );

        expect(await rawRuns(), isEmpty);
      },
    );

    test(
      'update under a token from before a reset throws and writes nothing',
      () async {
        final run = await store.create(
          token,
          kind: 'files',
          label: 'Selected files',
          autoImport: false,
        );
        final before = await rawRuns();
        await binding.rotate();
        clock.advance(const Duration(seconds: 1));

        await expectLater(
          store.update(
            token,
            run.runId,
            state: 'sending',
            filesPrepared: const Value(3),
          ),
          throwsA(isA<BindingFencedException>()),
        );

        expect(await rawRuns(), before);
      },
    );
  });

  test(
    'create stores a preparing run with a v4 UUID and the given values',
    () async {
      final run = await store.create(
        token,
        kind: 'files',
        label: 'Selected files',
        autoImport: true,
        filesFound: 4,
        bytesFound: 4096,
      );

      expect(
        run.runId,
        matches(
          RegExp(
            r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-'
            r'[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
          ),
        ),
      );
      expect(run.localBindingId, token);
      expect(run.kind, 'files');
      expect(run.label, 'Selected files');
      expect(run.rootPath, isNull);
      expect(run.autoImport, isTrue);
      expect(run.state, 'preparing');
      expect(run.filesFound, 4);
      expect(run.bytesFound, 4096);
      expect(run.createdAt, 5000);
      expect(run.updatedAt, 5000);

      final rows = await rawRuns();
      expect(rows, hasLength(1));
      expect(rows.single['run_id'], run.runId);
      expect(rows.single['auto_import'], 1);
      expect(rows.single['root_path'], isNull);
    },
  );

  test('a count never written reads null, never 0', () async {
    final run = await store.create(
      token,
      kind: 'files',
      label: 'Selected files',
      autoImport: false,
    );

    final found = await store.find(token, run.runId);

    expect(found!.filesFound, isNull);
    expect(found.bytesFound, isNull);
    expect(found.filesPrepared, isNull);
    expect(found.alreadyOnServer, isNull);
    expect(found.leftOut, isNull);
    expect(found.notSentLimit, isNull);
    final raw = (await rawRuns()).single;
    for (final key in [
      'files_found',
      'bytes_found',
      'files_prepared',
      'already_on_server',
      'left_out',
      'not_sent_limit',
    ]) {
      expect(raw[key], isNull, reason: key);
    }
  });

  test('find and forBinding read only the runs of this sign-in', () async {
    final a = await store.create(
      token,
      kind: 'files',
      label: 'Selected files',
      autoImport: false,
    );
    clock.advance(const Duration(seconds: 1));
    final b = await store.create(
      token,
      kind: 'folder',
      label: 'Music',
      rootPath: '/music',
      autoImport: false,
    );
    await db.customStatement(
      'INSERT INTO upload_runs (run_id, local_binding_id, kind, label, '
      "auto_import, state, created_at, updated_at) VALUES ('r-old', "
      "'an-older-sign-in', 'files', 'Selected files', 0, 'sending', 1, 1)",
    );

    expect(
      [for (final r in await store.forBinding(token)) r.runId],
      [a.runId, b.runId],
    );
    expect((await store.find(token, b.runId))!.rootPath, '/music');
    expect(await store.find(token, 'r-old'), isNull);
    expect(await store.find(token, 'missing'), isNull);
  });

  test('update changes the state and the counts it is given and leaves the '
      'rest', () async {
    final run = await store.create(
      token,
      kind: 'files',
      label: 'Selected files',
      autoImport: false,
      filesFound: 10,
      bytesFound: 500,
    );
    clock.advance(const Duration(seconds: 2));

    await store.update(
      token,
      run.runId,
      state: 'sending',
      filesPrepared: const Value(7),
      leftOut: const Value(0),
      alreadyOnServer: const Value(2),
    );

    final found = (await store.find(token, run.runId))!;
    expect(found.state, 'sending');
    expect(found.filesFound, 10);
    expect(found.bytesFound, 500);
    expect(found.filesPrepared, 7);
    expect(found.leftOut, 0, reason: 'a written 0 is a known 0');
    expect(found.alreadyOnServer, 2);
    expect(found.notSentLimit, isNull);
    expect(found.createdAt, 5000);
    expect(found.updatedAt, 7000);

    await store.update(token, run.runId, bytesFound: const Value(null));
    expect((await store.find(token, run.runId))!.bytesFound, isNull);
  });

  test('update never touches the run of another sign-in', () async {
    await db.customStatement(
      'INSERT INTO upload_runs (run_id, local_binding_id, kind, label, '
      "auto_import, state, created_at, updated_at) VALUES ('r-old', "
      "'an-older-sign-in', 'files', 'Selected files', 0, 'sending', 1, 1)",
    );

    await store.update(token, 'r-old', state: 'done');

    expect((await rawRuns()).single['state'], 'sending');
  });
  group('watchForBinding', () {
    test('a change of one run row is one select of upload_runs, and the '
        'runs it emits are the stored runs in order', () async {
      final recorder = SelectRecorder(capture: true);
      final watched = testDatabase(interceptor: recorder);
      final watchedToken = await seedTestBinding(watched, reconciled: true);
      final watchedStore = UploadRunStore(
        db: watched,
        binding: ServerBindingRepository(watched),
        clock: clock,
      );
      final first = await watchedStore.create(
        watchedToken,
        kind: 'files',
        label: 'Selected files',
        autoImport: false,
      );
      clock.advance(const Duration(seconds: 1));
      final second = await watchedStore.create(
        watchedToken,
        kind: 'folder',
        label: 'Music',
        rootPath: '/m',
        autoImport: true,
      );

      final seen = <List<UploadRun>>[];
      final listeners = <bool Function(List<UploadRun>)>[];
      final sub = watchedStore.watchForBinding(watchedToken).listen((runs) {
        seen.add(runs);
        for (final l in List.of(listeners)) {
          l(runs);
        }
      });
      addTearDown(sub.cancel);
      Future<List<UploadRun>> emitted(bool Function(List<UploadRun>) ok) =>
          waitForEmission<List<UploadRun>>(
            subscribe: (onValue) {
              bool listener(List<UploadRun> runs) {
                onValue(runs);
                return true;
              }

              listeners.add(listener);
              if (seen.isNotEmpty) onValue(seen.last);
              return () => listeners.remove(listener);
            },
            matches: ok,
          );

      final loaded = await emitted((runs) => runs.length == 2);
      expect([for (final r in loaded) r.runId], [first.runId, second.runId]);
      expect(loaded.last.rootPath, '/m');

      recorder.reset();
      final changed = emitted((runs) => runs.first.filesPrepared == 4);
      await watchedStore.update(
        watchedToken,
        first.runId,
        filesPrepared: const Value(4),
      );
      expect((await changed).first.filesPrepared, 4);
      expect(
        recorder.countMatching((sql) => sql.contains('upload_runs')),
        1,
        reason: 'the watch reads the rows once; nobody reads them again',
      );
    });

    test('a write that changes no run row emits nothing, and another '
        "sign-in's run is not seen", () async {
      final run = await store.create(
        token,
        kind: 'files',
        label: 'Selected files',
        autoImport: false,
      );
      final seen = <List<UploadRun>>[];
      final sub = store.watchForBinding(token).listen(seen.add);
      addTearDown(sub.cancel);
      await pumpEventQueue();
      expect(seen, hasLength(1));

      await db.customUpdate(
        "UPDATE upload_runs SET state = 'preparing' "
        "WHERE run_id = '${run.runId}'",
        updates: {db.uploadRuns},
      );
      await db
          .into(db.uploadRuns)
          .insert(
            UploadRunsCompanion.insert(
              runId: 'run-x',
              localBindingId: 'another-sign-in',
              kind: 'files',
              label: 'Selected files',
              autoImport: false,
              state: 'preparing',
              createdAt: 1,
              updatedAt: 1,
            ),
          );
      await pumpEventQueue();

      expect(seen, hasLength(1));
    });
  });
}
