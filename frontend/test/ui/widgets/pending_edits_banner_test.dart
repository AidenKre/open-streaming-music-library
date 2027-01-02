import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/ui/widgets/pending_edits_banner.dart';

import '../../helpers/pump_app.dart';
import '../../helpers/server_binding.dart';
import '../../helpers/test_database.dart';

void main() {
  testWidgets('a rejected edit is not silent: the banner counts it, and Review '
      'asks for the sheet of the edits to review', (tester) async {
    final db = testDatabase();
    await seedTestBinding(db); // queue/outbox writes are fenced
    await db.customStatement(
      'INSERT INTO pending_edits (uuid_id, values_json, write_mode, status, '
      'rejection_reason, updated_at) VALUES '
      '(\'u1\', \'{"title":"My Song"}\', \'db_only\', \'rejected\', '
      '\'Rejected by the server\', 0)',
    );
    await pumpApp(
      tester,
      const PendingEditsBanner(),
      scaffold: true,
      overrides: [databaseProvider.overrideWithValue(db)],
    );
    await tester.pump(); // first stream emission
    expect(find.text('1 edit rejected'), findsOneWidget);

    await _expectReviewOpensTheSheet(tester);
    // Flush drift's stream-close timers, which the end of the scope sets.
    await teardownTree(tester);
  });

  testWidgets('pending-only state shows a passive banner', (tester) async {
    final db = testDatabase();
    await seedTestBinding(db); // queue/outbox writes are fenced
    await db.customStatement(
      'INSERT INTO pending_edits (uuid_id, values_json, write_mode, status, '
      'updated_at) VALUES (\'u1\', \'{"title":"T"}\', \'db_only\', '
      '\'pending\', 0)',
    );

    await pumpApp(
      tester,
      const PendingEditsBanner(),
      scaffold: true,
      overrides: [databaseProvider.overrideWithValue(db)],
    );
    await tester.pump();

    expect(find.text('1 edit pending'), findsOneWidget);
    expect(find.text('Review'), findsNothing);
    expect(
      find.descendant(
        of: find.byType(PendingEditsBanner),
        matching: find.byType(Text),
      ),
      findsOneWidget,
    );
    expect(_bannerColor(tester), _colors(tester).secondaryContainer);

    // Flush drift's stream-close timers (see above).
    await teardownTree(tester);
  });

  // An edit the server refused with a sentence of its own (its admin must
  // act) waits: the banner shows the count and, under it, each sentence once.
  testWidgets("waiting edits show the server's sentences once each", (
    tester,
  ) async {
    const s1 =
        "The server doesn't have permission to read this music. "
        "The server's admin needs to fix it.";
    const s2 = 'Another sentence.';
    final db = testDatabase();
    await seedTestBinding(db); // queue/outbox writes are fenced
    for (final (uuid, reason) in [('u1', s1), ('u2', s1), ('u3', s2)]) {
      await db.customStatement(
        'INSERT INTO pending_edits (uuid_id, values_json, write_mode, status, '
        "rejection_reason, updated_at) VALUES (?, '{\"title\":\"T\"}', "
        "'db_only', 'pending', ?, 0)",
        [uuid, reason],
      );
    }

    await pumpApp(
      tester,
      const PendingEditsBanner(),
      scaffold: true,
      overrides: [databaseProvider.overrideWithValue(db)],
    );
    await tester.pump();
    await tester.pump();

    expect(find.text('3 edits pending'), findsOneWidget);
    expect(find.text(s1), findsOneWidget);
    expect(find.text(s2), findsOneWidget);
    expect(_bannerColor(tester), _colors(tester).errorContainer);
    await _expectReviewOpensTheSheet(tester);

    await teardownTree(tester);
  });

  testWidgets('the banner counts in words, singular and plural', (
    tester,
  ) async {
    final db = testDatabase();
    await seedTestBinding(db); // queue/outbox writes are fenced
    Future<void> insertEdit(String uuid, String status) => db.customStatement(
      'INSERT INTO pending_edits (uuid_id, values_json, write_mode, '
      'status, server_revision, updated_at) '
      "VALUES (?, '{\"genre\":\"Jazz\"}', 'db_only', ?, 9, 0)",
      [uuid, status],
    );
    await insertEdit('p1', 'pending');
    await insertEdit('p2', 'pending');
    await insertEdit('c1', 'conflicted');
    await pumpApp(
      tester,
      const PendingEditsBanner(),
      scaffold: true,
      overrides: [databaseProvider.overrideWithValue(db)],
    );
    await tester.pump();
    expect(find.text('2 edits pending • 1 edit in conflict'), findsOneWidget);

    await insertEdit('c2', 'conflicted');
    // customStatement does not notify drift's streams; a real write does.
    db.markTablesUpdated({db.pendingEdits});
    await tester.runAsync(pumpEventQueue);
    await tester.pump();
    expect(find.text('2 edits pending • 2 edits in conflict'), findsOneWidget);
    await teardownTree(tester);
  });
}

Future<void> _expectReviewOpensTheSheet(WidgetTester tester) async {
  await tester.tap(find.text('Review'));
  final providers = ProviderScope.containerOf(
    tester.element(find.byType(PendingEditsBanner)),
  );
  expect(
    [for (final it in providers.read(effectsQueueProvider)) it.effect],
    [const DestinationEffect(OpenEditConflict())],
  );
}

ColorScheme _colors(WidgetTester tester) =>
    Theme.of(tester.element(find.byType(PendingEditsBanner))).colorScheme;

Color? _bannerColor(WidgetTester tester) => tester
    .widget<Material>(
      find
          .descendant(
            of: find.byType(PendingEditsBanner),
            matching: find.byType(Material),
          )
          .first,
    )
    .color;
