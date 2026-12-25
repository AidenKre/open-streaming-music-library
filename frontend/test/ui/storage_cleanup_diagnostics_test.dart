// Pending owned-file cleanup contributes a "Sync & storage" diagnostics
// row: "Storage cleanup pending (N)" while rows wait for a retry, "Nothing
// pending" otherwise. The count is model state (a stream over
// `owned_file_cleanup`); the row only observes it.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/services/storage/owned_file_cleanup_providers.dart';
import 'package:frontend/ui/settings/storage_cleanup_diagnostics_view.dart';
import 'package:frontend/ui/settings/sync_storage_settings.dart';

import '../helpers/pump_app.dart';
import '../helpers/test_container.dart';
import '../helpers/test_database.dart';

void main() {
  test('the row is contributed to Sync & storage', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    expect(
      container.read(diagnosticsRowsProvider).map((r) => r.id),
      contains(storageCleanupDiagnosticsRow.id),
    );
  });

  test('the pending count follows the cleanup table', () async {
    final db = testDatabase();
    final container = testContainer(db: db);
    final seen = <int>[];
    // The next distinct count, attached before the write that should change
    // it; an error of the subscription fails the wait instead.
    Completer<int>? next;
    Future<int> nextCount() => (next = Completer<int>()).future;
    void settle(void Function(Completer<int> waiting) done) {
      final waiting = next;
      next = null;
      if (waiting != null) done(waiting);
    }

    var counted = nextCount();
    final sub = container.listen<AsyncValue<int>>(
      ownedFileCleanupPendingCountProvider,
      (_, value) {
        if (value case AsyncError(:final error, :final stackTrace)) {
          settle((waiting) => waiting.completeError(error, stackTrace));
          return;
        }
        final v = value.value;
        if (v != null && (seen.isEmpty || seen.last != v)) {
          seen.add(v);
          settle((waiting) => waiting.complete(v));
        }
      },
      onError: (error, stackTrace) =>
          settle((waiting) => waiting.completeError(error, stackTrace)),
      fireImmediately: true,
    );
    addTearDown(sub.close);

    expect(await counted, 0);
    counted = nextCount();
    // Through drift's API, as the cleanup's own writes are (a raw
    // customStatement notifies no stream).
    await db.transaction(() async {
      for (final path in ['/d/tracks/a', '/d/tracks/b']) {
        await db
            .into(db.ownedFileCleanupEntries)
            .insert(
              OwnedFileCleanupEntriesCompanion.insert(
                path: path,
                rootKind: 'downloads',
                createdAt: 1,
              ),
            );
      }
    });
    expect(await counted, 2);
    counted = nextCount();
    await (db.delete(
      db.ownedFileCleanupEntries,
    )..where((r) => r.path.equals('/d/tracks/a'))).go();
    expect(await counted, 1);
    expect(seen, [0, 2, 1]);
  });

  Future<void> pump(WidgetTester tester, WidgetBuilder build, int pending) =>
      pumpApp(
        tester,
        Builder(builder: build),
        overrides: [
          ownedFileCleanupPendingCountProvider.overrideWith(
            (ref) => Stream.value(pending),
          ),
        ],
        scaffold: true,
      );

  testWidgets('summary names the pending count', (tester) async {
    await pump(tester, storageCleanupDiagnosticsRow.buildSummary, 3);
    await tester.pump();
    expect(find.text('Storage cleanup'), findsOneWidget);
    expect(find.text('Storage cleanup pending (3)'), findsOneWidget);
    await teardownTree(tester);
  });

  testWidgets('summary with nothing pending', (tester) async {
    await pump(tester, storageCleanupDiagnosticsRow.buildSummary, 0);
    await tester.pump();
    expect(find.text('Nothing pending'), findsOneWidget);
    expect(find.textContaining('pending ('), findsNothing);
    await teardownTree(tester);
  });

  testWidgets('detail names the count and says it is retried', (tester) async {
    await pump(tester, storageCleanupDiagnosticsRow.buildDetail, 2);
    await tester.pump();
    expect(find.text('Storage cleanup pending (2)'), findsOneWidget);
    expect(find.textContaining('retried'), findsOneWidget);
    await teardownTree(tester);
  });
}
