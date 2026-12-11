// Reset for uploads. `quiesce()` cancels transfers, polling, status queries and
// the runner and returns promptly; the reset runs it after history and before
// durable submissions, without building the manager just to stop it. The
// Disconnect confirmation gets "N uploads not yet sent" for this binding's
// files whose bytes the server doesn't have (rows kept from an ended sign-in
// are counted too: a reset removes them). One manager per scope, sharing the
// scope's DurableSubmission.
import 'dart:async';

import 'package:drift/drift.dart' show QueryExecutor, QueryInterceptor;
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/uploads_api.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/services/dead_sign_in_records.dart';
import 'package:frontend/services/feature_providers.dart';
import 'package:frontend/services/local_reset_service.dart';
import 'package:frontend/services/operations/durable_submission.dart';
import 'package:frontend/services/uploads/upload_import_sync.dart';
import 'package:frontend/services/uploads/upload_manager.dart';
import 'package:frontend/services/uploads/upload_source.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/fake_clock.dart';
import '../../helpers/fake_uploads_api.dart';
import '../../helpers/run_async_until.dart';
import '../../helpers/server_binding.dart';
import '../../helpers/test_container.dart';
import '../../helpers/test_database.dart';
import '../../helpers/upload_manager_harness.dart';

void main() {
  group('quiesce', () {
    late UploadHarness h;
    late ValueNotifier<bool> visible;

    setUp(() async {
      visible = ValueNotifier(true);
      h = await UploadHarness.create(visible: visible);
      await h.verify();
    });
    tearDown(() => h.dispose());

    test('aborts transfers, stops polling and the runner; nothing is sent '
        'afterwards', () async {
      await h.manager.addFiles([
        await h.file('a.flac', 'abc'),
        await h.file('b.flac', 'abcd'),
      ]);
      await h.pump();
      final puts = h.api.openPuts;
      expect(puts, hasLength(2));

      await h.manager.quiesce();
      await h.pump();

      expect(puts.every((p) => p.aborted), isTrue);
      expect(h.timers.active, isEmpty);
      final calls = h.api.calls.length;
      h.manager.start();
      visible.value = false;
      visible.value = true;
      await h.pump();
      expect(h.api.calls.length, calls);
    });

    test(
      'a status query that never answers does not hold the quiesce',
      () async {
        await h.manager.addFiles([await h.file('a.flac', 'abc')]);
        await h.pump();
        h.api.onGetItem = (_) => Completer<UploadItem>().future;
        h.api.openPuts.single.fail(
          apiError(503, 'upload_slots_busy', retryable: true, retryAfterS: 1),
        );
        await h.pump();
        h.clock.advance(const Duration(seconds: 5));
        h.timers.fire();
        await h.pump();
        expect(h.api.calls.last, 'getItem u-2'); // hanging

        await expectLater(h.manager.quiesce(), completes);
      },
    );

    test('a quiesce while a file is being hashed: nothing more is hashed '
        'or stored, nothing is written afterwards, and the run stays '
        'preparing', () async {
      final writes = _Writes();
      final fresh = await UploadHarness.create(interceptor: writes);
      addTearDown(fresh.dispose);
      fresh.feature = const AdvertisedFeature(
        UploadsFeature(
          version: 1,
          limits: UploadLimits(receivesPerDevice: 2, maxFilesPerBatch: 2),
        ),
        fromCache: false,
      );
      final third = _HeldSource(await fresh.file('c.flac', 'abcde'));
      final fourth = _HeldSource(await fresh.file('d.flac', 'abcdef'));
      final adding = fresh.manager.addFiles([
        await fresh.file('a.flac', 'abc'),
        await fresh.file('b.flac', 'abcd'),
        third,
        fourth,
      ]);
      await withinTime(third.opened.future, reason: 'the third file read');
      // Changed while read: a preparation that went on would count it.
      fresh.writeFile(third, 'abcdefgh');

      await withinTurns(fresh.manager.quiesce(), reason: 'the quiesce');
      writes.armed = true;
      third.release.complete();
      await withinTime(adding, reason: 'the preparation ended');
      await pumpEventQueue();

      expect(writes.statements, isEmpty);
      expect(fourth.opens, 0);
      final run =
          (await fresh.db
                  .customSelect('SELECT state, files_prepared FROM upload_runs')
                  .get())
              .single
              .data;
      expect(run, {'state': 'preparing', 'files_prepared': 2});
      expect((await fresh.intents()).map((r) => r['batch_uuid']), [
        'u-1',
        'u-1',
      ]);
      expect((await fresh.submissions()).map((r) => r['operation_uuid']), [
        'u-1',
      ]);
    });

    test('a quiesce while a batch is being stored: nothing is written '
        'afterwards, and the next manager allocates the batch with the '
        'body the run froze', () async {
      final writes = _Writes();
      final fresh = await UploadHarness.create(interceptor: writes);
      addTearDown(fresh.dispose);
      Future<void>? quiescing;
      final stored = Completer<void>();
      final storing = Completer<void>();
      writes.beforeInsert = (statement) async {
        if (quiescing == null && statement.contains('upload_intents')) {
          quiescing = fresh.manager.quiesce();
          storing.complete();
          await stored.future;
        }
      };
      final adding = fresh.manager.addFiles([
        await fresh.file('a.flac', 'abc'),
      ]);
      await withinTime(storing.future, reason: 'the intents stored');
      var quiesced = false;
      unawaited(quiescing!.then((_) => quiesced = true));
      await pumpEventQueue();
      // The quiesce waits for the batch being stored.
      expect(quiesced, isFalse);
      stored.complete();
      await withinTurns(quiescing!, reason: 'the quiesce');
      writes.armed = true;
      await withinTurns(adding, reason: 'the preparation ended');
      await pumpEventQueue();
      expect(writes.statements, isEmpty);
      writes.armed = false;

      fresh.manager = fresh.build();
      fresh.manager.start();
      await fresh.verify();
      await fresh.pump();

      expect(fresh.api.calls, contains('allocate u-1'));
      final frozen =
          (await fresh.db
                  .customSelect(
                    "SELECT frozen_body_json, state FROM durable_submissions "
                    "WHERE operation_uuid = 'u-1'",
                  )
                  .get())
              .single
              .data;
      expect(frozen['state'], 'accepted');
      expect(fresh.api.allocations, [frozen['frozen_body_json']]);
    });

    test('a quiesce while the gate is unverified ends the wait', () async {
      final fresh = await UploadHarness.create();
      addTearDown(fresh.dispose);
      await fresh.manager.addFiles([await fresh.file('a.flac', 'abc')]);
      await expectLater(fresh.manager.quiesce(), completes);
      expect(fresh.api.calls, isEmpty);
    });
  });

  group('loss summary', () {
    late UploadHarness h;
    setUp(() async => h = await UploadHarness.create());
    tearDown(() => h.dispose());

    test('counts this binding\'s files not yet on the server, singular and '
        'plural; null when none', () async {
      final reporter = UploadLossReporter(intents: h.store, binding: h.binding);
      expect(await reporter.pendingLossSummary(), isNull);

      await h.manager.addFiles([await h.file('a.flac', 'abc')]);
      expect(await reporter.pendingLossSummary(), '1 upload not yet sent');

      await h.manager.addFiles([await h.file('b.flac', 'abcd')]);
      expect(await reporter.pendingLossSummary(), '2 uploads not yet sent');

      // States whose bytes the server has, or that ended, don't count.
      // A failed file stays on the server (Retry needs nothing from here).
      for (final s in [
        'validating',
        'review_ready',
        'imported',
        'cancelled',
        'failed',
        'rejected',
      ]) {
        await h.db.customStatement(
          "UPDATE upload_intents SET last_state = '$s' WHERE item_uuid = 'u-2'",
        );
        expect(
          await reporter.pendingLossSummary(),
          '1 upload not yet sent',
          reason: s,
        );
      }
      // Those that still need sending do; so does a part-received one.
      for (final s in [
        'allocated',
        'transferring',
        'receiving',
        'needs_reselect',
        'source_changed',
      ]) {
        await h.db.customStatement(
          "UPDATE upload_intents SET last_state = '$s' WHERE item_uuid = 'u-2'",
        );
        expect(
          await reporter.pendingLossSummary(),
          '2 uploads not yet sent',
          reason: s,
        );
      }

      // Kept from an ended sign-in: a reset removes them, so they count.
      await h.binding.rotate();
      expect(await reporter.pendingLossSummary(), '2 uploads not yet sent');
    });
  });

  // A log-out that kept the unsent records, then the same user's login took
  // them over: a file cut off mid-transfer continues from this device, under
  // the new sign-in.
  group('taken over after the same user signs in again', () {
    late UploadHarness h;
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      h = await UploadHarness.create();
      await h.verify();
    });
    tearDown(() => h.dispose());

    test('a file mid-transfer is sent again from this device', () async {
      await h.manager.addFiles([await h.file('a.flac', 'abc')]);
      await h.pump();
      expect(h.api.openPuts, hasLength(1));
      final item = h.api.openPuts.single.itemUuid;

      await h.manager.quiesce(); // the session ended
      final records = DeadSignInRecords(db: h.db, binding: h.binding);
      await records.keepForNextLogin(h.token);
      await h.binding.rotate();
      final token = (await h.binding.current())!.localBindingId;
      await records.takeOver(token);
      h.gate.gate.stop();
      await h.verify();
      h.manager = h.build();
      h.manager.start();
      await h.pump();

      expect(h.api.openPuts.map((p) => p.itemUuid), [item]);
      final row = (await h.intents()).single;
      expect(row['local_binding_id'], token);
      expect(row['last_state'], isNot('on_other_device'));
    });
  });

  group('scope wiring', () {
    late AppDatabase db;
    late ProviderContainer c;

    // The scope is disposed at the end of the case, before the database's
    // own close; a case that disposes its scope itself asks for none.
    ProviderContainer scope({bool disposeAtEnd = true}) {
      return testContainer(
        db: db,
        clock: FakeClock(),
        overrides: [
          autoVerifiedGateOverride(startOnRead: false),
          uploadsApiProvider.overrideWithValue(FakeUploadsApi()),
        ],
        disposeAtEnd: disposeAtEnd,
      );
    }

    setUp(() async {
      db = testDatabase();
      await seedTestBinding(db, reconciled: true);
      c = scope();
    });

    test('a reset quiesces uploads after history and before submissions, '
        'without building the manager', () async {
      final participants = c.read(localQuiescablesProvider);
      // Only this participant's place; the full list is pinned once, in
      // local_reset_service_test.dart.
      expect([
        for (final q in participants) q.quiesceName,
      ], containsAllInOrder(['history', 'uploads', 'submissions']));
      await participants
          .singleWhere((q) => q.quiesceName == 'uploads')
          .quiesce();
      expect(c.exists(uploadManagerProvider), isFalse);
    });

    test('the upload loss line is a Disconnect contributor', () async {
      expect(
        c.read(lossReportersProvider).whereType<UploadLossReporter>(),
        hasLength(1),
      );
    });

    test('one manager per scope, on the scope\'s DurableSubmission', () {
      final a = c.read(uploadManagerProvider);
      final b = c.read(uploadManagerProvider);
      expect(identical(a, b), isTrue);
      expect(
        identical(a.submissions, c.read(durableSubmissionProvider)),
        isTrue,
      );
    });

    // The library sync after an import needs no page; it lives as long as the
    // manager (built at cold start by recovery).
    test('TR-UPLOAD-06 the import sync lives with the manager', () {
      expect(c.exists(uploadImportSyncProvider), isFalse);
      c.read(uploadManagerProvider);
      expect(c.exists(uploadImportSyncProvider), isTrue);
    });

    test('disposing the scope quiesces the manager', () async {
      final own = scope(disposeAtEnd: false);
      final m = own.read(uploadManagerProvider);
      own.dispose();
      await Future<void>.delayed(Duration.zero);
      expect(m.isClosed, isTrue);
    });
  });
}

/// Records the writes that reach SQLite while [armed]; every insert waits
/// for [beforeInsert] first.
class _Writes extends QueryInterceptor {
  bool armed = false;
  final statements = <String>[];
  Future<void> Function(String statement)? beforeInsert;

  void _note(String statement) {
    if (armed) statements.add(statement);
  }

  @override
  Future<int> runInsert(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    await beforeInsert?.call(statement);
    _note(statement);
    return super.runInsert(executor, statement, args);
  }

  @override
  Future<int> runUpdate(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    _note(statement);
    return super.runUpdate(executor, statement, args);
  }

  @override
  Future<int> runDelete(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    _note(statement);
    return super.runDelete(executor, statement, args);
  }
}

/// A file whose reading waits for [release].
class _HeldSource extends FileUploadSource {
  _HeldSource(this._file)
    : super(
        path: _file.path,
        displayName: _file.displayName,
        length: _file.length,
        mtimeMs: _file.mtimeMs,
      );

  final FileUploadSource _file;
  final release = Completer<void>();

  /// Completed at the first read.
  final opened = Completer<void>();
  int opens = 0;

  @override
  Stream<List<int>> openRead() async* {
    opens++;
    if (!opened.isCompleted) opened.complete();
    await release.future;
    yield* _file.openRead();
  }

  @override
  Future<bool> unchangedSinceSelected() => _file.unchangedSinceSelected();
}
