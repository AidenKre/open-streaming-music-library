import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/api_client_provider.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/browse_repository.dart';
import 'package:frontend/services/edit_outbox.dart';
import 'package:frontend/ui/edit_controller.dart';
import 'package:frontend/ui/widgets/pending_edits_banner.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../../helpers/pump_app.dart';
import '../../helpers/server_binding.dart';
import '../../helpers/stamped_server.dart' show seedTrackRow;
import '../../helpers/test_database.dart';

const _twoInConflict = '2 edits pending • 2 edits in conflict';

void main() {
  testWidgets('rejected edit is visible with its reason and dismissible', (
    tester,
  ) async {
    final api = testApiClient(
      'http://localhost:8000',
      MockClient((_) async => http.Response('', 404)),
    );
    final db = testDatabase();
    await seedTestBinding(db); // queue/outbox writes are fenced
    await db.customStatement(
      'INSERT INTO pending_edits (uuid_id, values_json, write_mode, status, '
      'rejection_reason, updated_at) VALUES '
      '(\'u1\', \'{"title":"My Song"}\', \'db_only\', \'rejected\', '
      '\'Rejected by the server\', 0)',
    );
    // The name comes from the track on this device, else the edit's
    // original values (a rejected edit's new title was refused).
    await db.customStatement(
      'UPDATE pending_edits SET original_values_json = '
      '\'{"title":"My Song"}\' WHERE uuid_id = \'u1\'',
    );

    await pumpApp(
      tester,
      const PendingEditsBanner(),
      scaffold: true,
      overrides: [
        apiClientProvider.overrideWithValue(api),
        databaseProvider.overrideWithValue(db),
      ],
    );
    await tester.pump(); // first stream emission

    // A rejection is not silent: the banner surfaces it and invites review.
    expect(find.textContaining('1 edit rejected'), findsOneWidget);
    expect(find.text('Review'), findsOneWidget);

    await tester.tap(find.byType(InkWell));
    await tester.pump(); // start the sheet route
    await tester.pump(const Duration(seconds: 1)); // finish its animation
    expect(find.text('My Song'), findsOneWidget);
    expect(find.text('Rejected by the server'), findsOneWidget);

    await tester.tap(find.text('Dismiss'));
    await tester.pump(const Duration(seconds: 1));
    expect(await db.select(db.pendingEdits).get(), isEmpty);

    // Unmount the tree, then flush drift's stream-close timers (scheduled
    // during ProviderScope disposal) so the pending-timer invariant passes.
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
    expect(find.text('Review'), findsNothing);
    expect(_bannerColor(tester), _colors(tester).errorContainer);

    await teardownTree(tester);
  });

  testWidgets('Dismiss goes through EditControls', (tester) async {
    final db = testDatabase();
    await seedTestBinding(db); // queue/outbox writes are fenced
    await db.customStatement(
      'INSERT INTO pending_edits (uuid_id, values_json, write_mode, status, '
      'rejection_reason, updated_at) VALUES '
      '(\'u1\', \'{"title":"My Song"}\', \'db_only\', \'rejected\', '
      '\'Rejected by the server\', 0)',
    );
    final calls = <String>[];
    await pumpApp(
      tester,
      const PendingEditsBanner(),
      scaffold: true,
      overrides: [
        databaseProvider.overrideWithValue(db),
        editControlsProvider.overrideWithValue(_RecordingEdits(calls)),
      ],
    );
    await tester.pump();
    await tester.tap(find.text('Review'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Dismiss'));
    await tester.pump();
    expect(calls, ['dismiss 1']);
    // Unmount inside the test so drift's stream-close timer is flushed.
    await teardownTree(tester);
  });

  // Counts in words; a track is named for a person (Title — Artist, else
  // the edit's original values, else Unknown track), never by its internal
  // ID.
  group('the words of the banner and its conflicts', () {
    const id = '3f2c9a00-0000-4000-8000-000000000001';

    Future<AppDatabase> openDb() async {
      final db = testDatabase();
      await seedTestBinding(db); // queue/outbox writes are fenced
      return db;
    }

    Future<void> insertEdit(
      AppDatabase db,
      String uuid, {
      required String status,
      String values = '{"genre":"Jazz"}',
      String? original,
    }) => db.customStatement(
      'INSERT INTO pending_edits (uuid_id, values_json, write_mode, '
      'status, server_revision, original_values_json, updated_at) '
      "VALUES (?, ?, 'db_only', ?, 9, ?, 0)",
      [uuid, values, status, original],
    );

    Future<void> pumpBanner(
      WidgetTester tester,
      AppDatabase db, {
      EditControls? edits,
      bool trackLookupFails = false,
    }) async {
      await pumpApp(
        tester,
        const PendingEditsBanner(),
        scaffold: true,
        overrides: [
          apiClientProvider.overrideWithValue(
            testApiClient(
              'http://localhost:8000',
              MockClient((_) async => http.Response('', 404)),
            ),
          ),
          databaseProvider.overrideWithValue(db),
          if (edits != null) editControlsProvider.overrideWithValue(edits),
          if (trackLookupFails)
            browseRepositoryProvider.overrideWithValue(_FailingTrackLookup(db)),
        ],
      );
      await tester.pump();
    }

    Future<void> openSheet(WidgetTester tester) async {
      await tester.tap(find.text('Review'));
      await tester.pumpAndSettle();
    }

    testWidgets('the banner counts in words, singular and plural', (
      tester,
    ) async {
      final db = await openDb();
      await insertEdit(db, 'p1', status: 'pending');
      await insertEdit(db, 'p2', status: 'pending');
      await insertEdit(db, 'c1', status: 'conflicted');
      await pumpBanner(tester, db);
      expect(find.text('2 edits pending • 1 edit in conflict'), findsOneWidget);

      await insertEdit(db, 'c2', status: 'conflicted');
      // customStatement does not notify drift's streams; a real write does.
      db.markTablesUpdated({db.pendingEdits});
      await tester.runAsync(pumpEventQueue);
      await tester.pump();
      expect(find.text(_twoInConflict), findsOneWidget);
      await teardownTree(tester);
    });

    for (final (button, expected) in [
      ('Keep mine', ['keep 1']),
      ('Take server', ['take 1']),
      ('Decide later', <String>[]),
    ]) {
      testWidgets(
        'a conflict reads "Title — Artist" from this device; $button',
        (tester) async {
          final db = await openDb();
          await seedTrackRow(db, id, title: 'Song'); // artist 'OldA'
          await insertEdit(db, id, status: 'conflicted');
          final calls = <String>[];
          await pumpBanner(tester, db, edits: _RecordingEdits(calls));
          await openSheet(tester);

          expect(find.text('Song — OldA'), findsOneWidget);
          expect(find.textContaining(id), findsNothing);

          await tester.tap(find.text('Song — OldA'));
          await tester.pumpAndSettle();
          expect(
            find.textContaining(
              '“Song — OldA” changed on the server since '
              'you edited it.',
            ),
            findsOneWidget,
          );
          expect(find.textContaining(id), findsNothing);

          await tester.tap(find.text(button));
          await tester.pumpAndSettle();
          expect(find.byType(AlertDialog), findsNothing);
          expect(calls, expected);
          await teardownTree(tester);
        },
      );
    }

    testWidgets('without the track on this device, the edit\'s original values '
        'name it', (tester) async {
      final db = await openDb();
      await insertEdit(
        db,
        id,
        status: 'conflicted',
        original: '{"title":"Before","artist":"Band"}',
      );
      await pumpBanner(tester, db);
      await openSheet(tester);
      expect(find.text('Before — Band'), findsOneWidget);
      expect(find.textContaining(id), findsNothing);
      await teardownTree(tester);
    });

    // A failed track lookup must never empty the sheet; the row keeps a name
    // (the edit's original values, else "Unknown track") and every button
    // still works.
    for (final (button, expected) in [
      ('Keep mine', ['keep 1']),
      ('Take server', ['take 1']),
      ('Decide later', <String>[]),
    ]) {
      testWidgets('a failed track lookup still lists the conflict; $button', (
        tester,
      ) async {
        final db = await openDb();
        await seedTrackRow(db, id, title: 'Song');
        await insertEdit(
          db,
          id,
          status: 'conflicted',
          original: '{"title":"Before","artist":"Band"}',
        );
        final calls = <String>[];
        await pumpBanner(
          tester,
          db,
          edits: _RecordingEdits(calls),
          trackLookupFails: true,
        );
        await openSheet(tester);

        expect(find.text('Nothing to review'), findsNothing);
        expect(find.text('Before — Band'), findsOneWidget);
        expect(find.textContaining(id), findsNothing);

        await tester.tap(find.text('Before — Band'));
        await tester.pumpAndSettle();
        await tester.tap(find.text(button));
        await tester.pumpAndSettle();
        expect(calls, expected);
        await teardownTree(tester);
      });
    }

    testWidgets('a failed track lookup with no original values reads "Unknown '
        'track"', (tester) async {
      final db = await openDb();
      await insertEdit(db, id, status: 'rejected', values: '{"genre":"Rock"}');
      await pumpBanner(tester, db, trackLookupFails: true);
      await openSheet(tester);
      expect(find.text('Unknown track'), findsOneWidget);
      expect(find.text('Dismiss'), findsOneWidget);
      await teardownTree(tester);
    });

    testWidgets('with neither, "Unknown track", never the ID', (tester) async {
      final db = await openDb();
      await insertEdit(db, id, status: 'rejected', values: '{"genre":"Rock"}');
      await pumpBanner(tester, db);
      await openSheet(tester);
      expect(find.text('Unknown track'), findsOneWidget);
      expect(find.textContaining(id), findsNothing);
      await teardownTree(tester);
    });
  });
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

class _RecordingEdits implements EditControls {
  _RecordingEdits(this.calls);
  final List<String> calls;
  @override
  Future<bool> hasPendingMasterWrite(String uuidId) async => false;
  @override
  Future<List<String>> suggestions(String fieldKey, String query) async =>
      const [];
  @override
  Future<EditSavePlan> planSave(
    TrackUI t,
    MetadataEdit e,
    EditWriteMode m,
  ) async => EditSavePlan.ready;
  @override
  Future<EditSubmitted> submit(
    TrackUI t,
    MetadataEdit e,
    EditWriteMode m,
  ) async => EditSubmitted.online;
  @override
  Future<void> resolveKeepMine(int entryId) async => calls.add('keep $entryId');
  @override
  Future<void> resolveTakeServer(int entryId) async =>
      calls.add('take $entryId');
  @override
  Future<void> dismissRejected(int entryId) async =>
      calls.add('dismiss $entryId');
}

/// The local track read fails (a database error).
class _FailingTrackLookup extends BrowseRepository {
  _FailingTrackLookup(super.db);

  @override
  Future<List<TrackUI>> getTracksByUuids(List<String> uuids) async =>
      throw StateError('track read failed');
}
