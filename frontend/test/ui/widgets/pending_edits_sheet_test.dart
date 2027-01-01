import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/api_client_provider.dart';
import 'package:frontend/database/database.dart';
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

class _OpenButton extends StatelessWidget {
  const _OpenButton();

  @override
  Widget build(BuildContext context) => TextButton(
    onPressed: () => showEditIssues(context),
    child: const Text('Open'),
  );
}

/// Opens the sheet over these edits.
Future<void> _openSheet(
  WidgetTester tester, {
  List<String> waitingFor = const [],
  List<EditIssue> conflicts = const [],
}) async {
  await pumpApp(
    tester,
    const _OpenButton(),
    scaffold: true,
    overrides: [
      conflictedEditIssuesProvider.overrideWith((ref) => conflicts),
      rejectedEditIssuesProvider.overrideWith((ref) => const []),
      waitingEditSentencesProvider.overrideWith(
        (ref) => Stream.value(waitingFor),
      ),
    ],
  );
  await tester.tap(find.text('Open'));
  await tester.pumpAndSettle();
}

void _waitingTests() {
  const sentences = ['The disk is full.', 'The music folder is read-only.'];

  testWidgets('the sheet lists what waiting edits wait for, without a '
      'conflict or a rejection', (tester) async {
    await _openSheet(tester, waitingFor: sentences);
    for (final sentence in sentences) {
      expect(find.text(sentence), findsOneWidget);
    }
    expect(find.text('Nothing to review'), findsNothing);
    await teardownTree(tester);
  });

  testWidgets('the sheet lists it below the conflicts', (tester) async {
    await _openSheet(
      tester,
      waitingFor: sentences,
      conflicts: const [EditIssue(entryId: 1, name: 'Naima')],
    );
    expect(
      tester.getTopLeft(find.text(sentences.first)).dy,
      greaterThan(tester.getTopLeft(find.text('Naima')).dy),
    );
    await teardownTree(tester);
  });
}

void main() {
  _waitingTests();
  _rejectionTests();
  _conflictTests();
}

const _id = '3f2c9a00-0000-4000-8000-000000000001';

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

Future<void> pumpOpener(
  WidgetTester tester,
  AppDatabase db, {
  EditControls? edits,
  bool trackLookupFails = false,
}) async {
  await pumpApp(
    tester,
    const _OpenButton(),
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
}

Future<void> openSheet(WidgetTester tester) async {
  await tester.tap(find.text('Open'));
  await tester.pumpAndSettle();
}

void _rejectionTests() {
  testWidgets('a rejected edit shows its reason and Dismiss removes it', (
    tester,
  ) async {
    final db = await openDb();
    // The name comes from the track on this device, else the edit's
    // original values (a rejected edit's new title was refused).
    await db.customStatement(
      'INSERT INTO pending_edits (uuid_id, values_json, write_mode, status, '
      'rejection_reason, original_values_json, updated_at) VALUES '
      '(\'u1\', \'{"title":"My Song"}\', \'db_only\', \'rejected\', '
      '\'Rejected by the server\', \'{"title":"My Song"}\', 0)',
    );
    await pumpOpener(tester, db);
    await openSheet(tester);
    expect(find.text('My Song'), findsOneWidget);
    expect(find.text('Rejected by the server'), findsOneWidget);

    await tester.tap(find.text('Dismiss'));
    await tester.pump(const Duration(seconds: 1));
    expect(await db.select(db.pendingEdits).get(), isEmpty);
    await teardownTree(tester);
  });

  testWidgets('Dismiss goes through EditControls', (tester) async {
    final db = await openDb();
    await insertEdit(db, 'u1', status: 'rejected');
    final calls = <String>[];
    await pumpOpener(tester, db, edits: _RecordingEdits(calls));
    await openSheet(tester);
    await tester.tap(find.text('Dismiss'));
    await tester.pump();
    expect(calls, ['dismiss 1']);
    await teardownTree(tester);
  });

  testWidgets('a failed track lookup with no original values reads "Unknown '
      'track"', (tester) async {
    final db = await openDb();
    await insertEdit(db, _id, status: 'rejected', values: '{"genre":"Rock"}');
    await pumpOpener(tester, db, trackLookupFails: true);
    await openSheet(tester);
    expect(find.text('Unknown track'), findsOneWidget);
    expect(find.text('Dismiss'), findsOneWidget);
    await teardownTree(tester);
  });

  testWidgets('with neither, "Unknown track", never the ID', (tester) async {
    final db = await openDb();
    await insertEdit(db, _id, status: 'rejected', values: '{"genre":"Rock"}');
    await pumpOpener(tester, db);
    await openSheet(tester);
    expect(find.text('Unknown track'), findsOneWidget);
    expect(find.textContaining(_id), findsNothing);
    await teardownTree(tester);
  });
}

void _conflictTests() {
  for (final (button, expected) in [
    ('Keep mine', ['keep 1']),
    ('Take server', ['take 1']),
    ('Decide later', <String>[]),
  ]) {
    testWidgets('a conflict reads "Title — Artist" from this device; $button', (
      tester,
    ) async {
      final db = await openDb();
      await seedTrackRow(db, _id, title: 'Song'); // artist 'OldA'
      await insertEdit(db, _id, status: 'conflicted');
      final calls = <String>[];
      await pumpOpener(tester, db, edits: _RecordingEdits(calls));
      await openSheet(tester);

      expect(find.text('Song — OldA'), findsOneWidget);
      expect(find.textContaining(_id), findsNothing);

      await tester.tap(find.text('Song — OldA'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining(
          '“Song — OldA” changed on the server since '
          'you edited it.',
        ),
        findsOneWidget,
      );
      expect(find.textContaining(_id), findsNothing);

      await tester.tap(find.text(button));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(calls, expected);
      await teardownTree(tester);
    });
  }

  testWidgets('without the track on this device, the edit\'s original values '
      'name it', (tester) async {
    final db = await openDb();
    await insertEdit(
      db,
      _id,
      status: 'conflicted',
      original: '{"title":"Before","artist":"Band"}',
    );
    await pumpOpener(tester, db);
    await openSheet(tester);
    expect(find.text('Before — Band'), findsOneWidget);
    expect(find.textContaining(_id), findsNothing);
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
      await seedTrackRow(db, _id, title: 'Song');
      await insertEdit(
        db,
        _id,
        status: 'conflicted',
        original: '{"title":"Before","artist":"Band"}',
      );
      final calls = <String>[];
      await pumpOpener(
        tester,
        db,
        edits: _RecordingEdits(calls),
        trackLookupFails: true,
      );
      await openSheet(tester);

      expect(find.text('Nothing to review'), findsNothing);
      expect(find.text('Before — Band'), findsOneWidget);
      expect(find.textContaining(_id), findsNothing);

      await tester.tap(find.text('Before — Band'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(button));
      await tester.pumpAndSettle();
      expect(calls, expected);
      await teardownTree(tester);
    });
  }
}

class _RecordingEdits implements EditControls {
  _RecordingEdits(this.calls);
  final List<String> calls;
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
