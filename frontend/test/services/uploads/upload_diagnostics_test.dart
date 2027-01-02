// Uploads' "Sync & storage" diagnostics row. The model counts this sign-in's
// files still to send (pending) and those held back until the user acts
// (quarantined: reselect, changed source, refused allocation), and its runs
// that are still preparing their files or wait for their folder; the view only
// observes it.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/services/uploads/upload_diagnostics.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/ui/settings/sync_storage_settings.dart';
import 'package:frontend/ui/settings/upload_diagnostics_view.dart';

import '../../helpers/pump_app.dart';
import '../../helpers/server_binding.dart';
import '../../helpers/test_container.dart';
import '../../helpers/test_database.dart';

Future<void> _insert(
  AppDatabase db,
  String item,
  String state, {
  required String token,
}) => db.customStatement(
  "INSERT INTO upload_intents (item_uuid, batch_uuid, selection_index, "
  "display_name, last_state, local_binding_id, created_at, updated_at) "
  "VALUES ('$item', 'b', 0, '$item.flac', '$state', '$token', 1, 1)",
);

Future<void> _insertRun(
  AppDatabase db,
  String id,
  String state, {
  required String token,
}) => db.customStatement(
  "INSERT INTO upload_runs (run_id, local_binding_id, kind, label, "
  "auto_import, state, created_at, updated_at) "
  "VALUES ('$id', '$token', 'folder', '$id', 0, '$state', 1, 1)",
);

/// The line for 500 files of an upload in [state].
Future<String> _summaryOf500(String state) async {
  final db = testDatabase();
  final token = await seedTestBinding(db, reconciled: true);
  final c = testContainer(db: db);
  await _insertRun(db, 'r', state, token: token);
  for (var i = 0; i < 500; i++) {
    await _insert(db, 'i$i', 'allocated', token: token);
  }
  if (state == 'needs_folder') {
    await _insert(db, 'again', 'needs_reselect', token: token);
  }
  await db.customStatement("UPDATE upload_intents SET run_id = 'r'");
  c.listen(uploadDiagnosticsProvider, (_, _) {});
  return (await c.read(uploadDiagnosticsProvider.future)).summary;
}

void _waitingTests() {
  test('files of an upload that waits for its folder do not wait to be sent, '
      'and those of one that sends are told as files', () async {
    expect(
      await _summaryOf500('needs_folder'),
      '1 upload waiting for its folder',
    );
    expect(await _summaryOf500('sending'), '500 files waiting to send');
  });
}

void main() {
  _followTests();
  _waitingTests();
  group('counts', () {
    late AppDatabase db;
    late ProviderContainer c;
    late String token;
    setUp(() async {
      db = testDatabase();
      token = await seedTestBinding(db, reconciled: true);
      c = testContainer(db: db);
    });

    test('pending and quarantined count only this sign-in', () async {
      for (final (i, s) in [
        ('p1', 'allocating'),
        ('p2', 'allocated'),
        ('p3', 'transferring'),
        ('p4', 'cancelling'),
        ('q1', 'needs_reselect'),
        ('q2', 'source_changed'),
        ('q3', 'rejected'),
        ('d1', 'validating'),
        ('d2', 'review_ready'),
        ('d3', 'imported'),
        ('d4', 'cancelled'),
        ('d5', 'failed'),
      ]) {
        await _insert(db, i, s, token: token);
      }
      await _insert(db, 'old', 'allocated', token: 'earlier-token');
      await _insert(db, 'old2', 'rejected', token: 'earlier-token');

      final seen = <UploadDiagnostics>[];
      final sub = c.listen(uploadDiagnosticsProvider, (_, next) {
        if (next.value != null) seen.add(next.value!);
      }, fireImmediately: true);
      addTearDown(sub.close);
      await pumpEventQueue();

      final d = seen.last;
      expect(d.pending, 4);
      expect(d.quarantined, 3);
    });

    test('runs preparing or waiting for their folder are counted; other states '
        'and other sign-ins are not', () async {
      await _insertRun(db, 'r1', 'preparing', token: token);
      await _insertRun(db, 'r2', 'needs_folder', token: token);
      await _insertRun(db, 'r3', 'sending', token: token);
      await _insertRun(db, 'r4', 'done', token: token);
      await _insertRun(db, 'r5', 'stopped_at_limit', token: token);
      await _insertRun(db, 'r6', 'preparing', token: 'earlier-token');

      final seen = <UploadDiagnostics>[];
      final sub = c.listen(uploadDiagnosticsProvider, (_, next) {
        if (next.value != null) seen.add(next.value!);
      }, fireImmediately: true);
      addTearDown(sub.close);
      await pumpEventQueue();

      final d = seen.last;
      expect(d.preparing, 1);
      expect(d.waitingForFolder, 1);
      expect(d.pending, 0);
      expect(d.quarantined, 0);
    });

    test('the watch ends with its last listener', () async {
      final sub = c.listen(uploadDiagnosticsProvider, (_, _) {});
      await pumpEventQueue();
      expect(c.exists(uploadDiagnosticsProvider), isTrue);
      sub.close();
      await pumpEventQueue();
      expect(c.exists(uploadDiagnosticsProvider), isFalse);
    });
  });

  group('row', () {
    Future<void> pump(
      WidgetTester tester,
      WidgetBuilder build,
      UploadDiagnostics d,
    ) => pumpApp(
      tester,
      Builder(builder: build),
      scaffold: true,
      overrides: [
        uploadDiagnosticsProvider.overrideWith((ref) => Stream.value(d)),
      ],
    );

    test('the row is contributed to Sync & storage', () {
      final container = testContainer();
      expect(
        container.read(diagnosticsRowsProvider).map((r) => r.id),
        contains(uploadDiagnosticsRow.id),
      );
    });

    testWidgets('summary: held-back files first, then files to send', (
      tester,
    ) async {
      await pump(
        tester,
        uploadDiagnosticsRow.buildSummary,
        const UploadDiagnostics(
          pending: 2,
          quarantined: 1,
          waitingForFolder: 0,
          preparing: 0,
        ),
      );
      await tester.pump();
      expect(find.text('Uploads'), findsOneWidget);
      expect(find.text('1 file needs your attention'), findsOneWidget);
      await teardownTree(tester);

      await pump(
        tester,
        uploadDiagnosticsRow.buildSummary,
        const UploadDiagnostics(
          pending: 2,
          quarantined: 0,
          waitingForFolder: 0,
          preparing: 0,
        ),
      );
      await tester.pump();
      expect(find.text('2 files waiting to send'), findsOneWidget);
      await teardownTree(tester);

      await pump(
        tester,
        uploadDiagnosticsRow.buildSummary,
        const UploadDiagnostics(
          pending: 0,
          quarantined: 0,
          waitingForFolder: 0,
          preparing: 0,
        ),
      );
      await tester.pump();
      expect(find.text('Nothing waiting to send'), findsOneWidget);
      await teardownTree(tester);
    });

    testWidgets(
      'summary: a run being prepared or waiting for its folder, only when '
      'nothing else is shown',
      (tester) async {
        Future<void> expectText(
          int pending,
          int waitingForFolder,
          int preparing,
          String text,
        ) async {
          await pump(
            tester,
            uploadDiagnosticsRow.buildSummary,
            UploadDiagnostics(
              pending: pending,
              quarantined: 0,
              waitingForFolder: waitingForFolder,
              preparing: preparing,
            ),
          );
          await tester.pump();
          expect(find.text(text), findsOneWidget);
          await teardownTree(tester);
        }

        await expectText(0, 0, 1, '1 upload being prepared');
        await expectText(0, 0, 3, '3 uploads being prepared');
        await expectText(0, 2, 1, '2 uploads waiting for their folders');
        await expectText(0, 1, 0, '1 upload waiting for its folder');
        await expectText(2, 1, 1, '2 files waiting to send');
      },
    );
  });
}

void _followTests() {
  group('counts', () {
    late AppDatabase db;
    late ProviderContainer c;
    late String token;
    setUp(() async {
      db = testDatabase();
      token = await seedTestBinding(db, reconciled: true);
      c = testContainer(db: db);
    });

    testWidgets('follows run writes', (tester) async {
      final seen = <int>[];
      final sub = c.listen(uploadDiagnosticsProvider, (_, next) {
        if (next.value != null) seen.add(next.value!.preparing);
      }, fireImmediately: true);
      await tester.pump(UploadIntentStore.countGap);
      // A write through the database API notifies the stream.
      await db.customInsert(
        "INSERT INTO upload_runs (run_id, local_binding_id, kind, label, "
        "auto_import, state, created_at, updated_at) "
        "VALUES ('r1', '$token', 'folder', 'r1', 0, 'preparing', 1, 1)",
        updates: {db.uploadRuns},
      );
      await tester.pump(UploadIntentStore.countGap);
      await db.customUpdate(
        "UPDATE upload_runs SET state = 'sending' WHERE run_id = 'r1'",
        updates: {db.uploadRuns},
      );
      await tester.pump(UploadIntentStore.countGap);
      expect(seen.toSet().toList()..sort(), [0, 1]);
      expect(seen.first, 0);
      expect(seen.last, 0);
      expect(seen.contains(1), isTrue);
      sub.close();
      await tester.pump(UploadIntentStore.countGap);
    });

    testWidgets('follows writes', (tester) async {
      final seen = <int>[];
      final sub = c.listen(uploadDiagnosticsProvider, (_, next) {
        if (next.value != null) seen.add(next.value!.pending);
      }, fireImmediately: true);
      await tester.pump(UploadIntentStore.countGap);
      // A Drift write through the database API notifies the stream.
      await db
          .into(db.uploadIntents)
          .insert(
            UploadIntentsCompanion.insert(
              itemUuid: 'n',
              batchUuid: 'b',
              selectionIndex: 0,
              displayName: 'n.flac',
              lastState: 'allocated',
              localBindingId: token,
              createdAt: 1,
              updatedAt: 1,
            ),
          );
      await tester.pump(UploadIntentStore.countGap);
      expect(seen.first, 0);
      expect(seen.last, 1);
      sub.close();
      await tester.pump(UploadIntentStore.countGap);
    });

    testWidgets('a write soon after the last read of the counts waits for the '
        'pace of the other counts', (tester) async {
      final db = testDatabase();
      final token = await seedTestBinding(db, reconciled: true);
      final c = testContainer(db: db, disposeAtEnd: false);
      final seen = <int>[];
      final sub = c.listen(uploadDiagnosticsProvider, (_, next) {
        if (next.value != null) seen.add(next.value!.pending);
      });
      await tester.pump();
      await tester.pump(UploadIntentStore.countGap);
      for (final item in ['a', 'b', 'c']) {
        await _insert(db, item, 'allocated', token: token);
        db.markTablesUpdated([db.uploadIntents]);
        await tester.pump();
      }

      expect(seen, [0, 1], reason: 'the first write is read at once');
      await tester.pump(UploadIntentStore.countGap);
      expect(seen, [0, 1, 3]);

      sub.close();
      c.dispose();
      await tester.pump(UploadIntentStore.countGap);
    });
  });
}
