// Pending owned-file cleanup contributes a "Sync & storage" diagnostics
// row: "Storage cleanup pending (N)" while rows wait for a retry, "Nothing
// pending" otherwise. The count is model state (a stream over
// `owned_file_cleanup`); the row only observes it.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/services/storage/owned_file_cleanup_providers.dart';
import 'package:frontend/ui/settings/storage_cleanup_diagnostics_view.dart';
import 'package:frontend/ui/settings/sync_storage_settings.dart';

import '../helpers/pump_app.dart';
import '../helpers/shown_states.dart';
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
    final seen = <int?>[];
    // Stays listened to, so that one watch of the table sees both writes.
    container.listen(
      ownedFileCleanupPendingCountProvider,
      (_, count) => seen.add(count.value),
    );
    // Through drift's API, as the cleanup's own writes are (a raw
    // customStatement notifies no stream).
    Future<void> addEntries() => db.transaction(() async {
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

    Future<void> removeOne() => (db.delete(
      db.ownedFileCleanupEntries,
    )..where((r) => r.path.equals('/d/tracks/a'))).go();

    /// The next count after [change] that is not [last].
    Future<int> countAfter(Future<void> Function() change, int last) async {
      final count = await container.shows(
        ownedFileCleanupPendingCountProvider,
        (count) => count.hasError || count.value != last,
        trigger: change,
        onlyChanges: true,
      );
      return count.requireValue;
    }

    final before = await container.shows(
      ownedFileCleanupPendingCountProvider,
      (count) => count.hasValue || count.hasError,
    );
    expect(before.requireValue, 0);
    expect(await countAfter(addEntries, 0), 2);
    expect(await countAfter(removeOne, 2), 1);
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
}
