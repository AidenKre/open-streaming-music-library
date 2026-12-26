import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/app_info.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/app_info_service.dart';
import 'package:frontend/services/edit_outbox.dart';
import 'package:frontend/ui/edit_controller.dart';
import 'package:frontend/ui/get_info_page.dart';

import '../helpers/pump_app.dart';
import '../helpers/server_binding.dart';
import '../helpers/test_database.dart';
import '../helpers/test_offline.dart';

const _track = TrackUI(
  uuidId: 'u1',
  createdAt: 0,
  lastUpdated: 0,
  title: 'Old Title',
  artist: 'Old Artist',
  album: 'Old Album',
  codec: 'flac',
  duration: 200,
  bitrateKbps: 1000,
  sampleRateHz: 44100,
  channels: 2,
  hasAlbumArt: false,
);

TrackUI _withBitrate(double? kbps) => TrackUI(
  uuidId: 'u1',
  createdAt: 0,
  lastUpdated: 0,
  title: 'Old Title',
  artist: 'Old Artist',
  album: 'Old Album',
  codec: 'flac',
  duration: 200,
  bitrateKbps: kbps,
  sampleRateHz: 44100,
  channels: 2,
  hasAlbumArt: false,
);

const _withRevision = TrackUI(
  uuidId: 'u1',
  createdAt: 0,
  lastUpdated: 0,
  revision: 7,
  title: 'Old Title',
  artist: 'Old Artist',
  album: 'Old Album',
  codec: 'flac',
  duration: 200,
  bitrateKbps: 900,
  sampleRateHz: 44100,
  channels: 2,
  hasAlbumArt: false,
);

Future<AppDatabase> _pump(
  WidgetTester tester, {
  AppInfo? caps,
  Future<void> Function(AppDatabase db)? seed,
  TrackUI track = _track,
  Size? surface,
}) async {
  // [surface]: a tall one makes the whole form + info rows build (the
  // ListView is lazy, so off-screen widgets wouldn't be in the tree on the
  // default 800x600); only the cases that read every row ask for it.
  final db = testDatabase();
  await seedTestBinding(db); // queue/outbox writes are fenced
  if (seed != null) await seed(db);
  await pumpApp(
    tester,
    GetInfoPage(track: track),
    surface: surface,
    overrides: [
      databaseProvider.overrideWithValue(db),
      appInfoProvider.overrideWith((ref) async => caps ?? defaultAppInfo()),
      // Offline so Save just enqueues (no flush / network) in these tests.
      offlineModeProvider.overrideWith(() => TestOffline(true)),
    ],
  );
  await tester.pumpAndSettle();
  return db;
}

Future<List<PendingEdit>> _pending(AppDatabase db) =>
    db.select(db.pendingEdits).get();

Future<void> _enterEditMode(WidgetTester tester) async {
  await tester.tap(find.widgetWithText(TextButton, 'Edit'));
  await tester.pumpAndSettle();
}

/// The form's lazy list builds the master-file switch only near the view;
/// on the binding's normal surface it has to be scrolled into it.
Future<void> _showMasterSwitch(
  WidgetTester tester,
) => tester.scrollUntilVisible(
  find.text('Update master file on server'),
  200,
  // The page's list is the first scrollable; the text fields have their own.
  scrollable: find.byType(Scrollable).first,
);

Finder _dialogText(String text) =>
    find.descendant(of: find.byType(AlertDialog), matching: find.text(text));

void main() {
  testWidgets('opens in view-only mode with metadata and info rows', (
    tester,
  ) async {
    await _pump(tester, surface: const Size(1200, 4000));

    // Metadata tier (labels from capabilities, values from the track).
    expect(find.text('Title'), findsOneWidget);
    expect(find.text('Artist'), findsOneWidget);
    expect(find.text('Genre'), findsOneWidget);
    expect(find.text('Old Title'), findsOneWidget);
    expect(find.text('Old Artist'), findsOneWidget);
    // Info tier.
    expect(find.text('Codec'), findsOneWidget);
    expect(find.text('Path'), findsOneWidget);
    expect(find.text('44100 Hz'), findsOneWidget);
    // Opens view-only: no editable fields or save controls yet.
    expect(find.byType(TextField), findsNothing);
    expect(find.widgetWithText(TextButton, 'Edit'), findsOneWidget);
    expect(find.widgetWithText(TextButton, 'Save'), findsNothing);
    expect(find.widgetWithText(TextButton, 'Cancel'), findsNothing);
  });

  testWidgets('bitrate row shows a known bitrate', (tester) async {
    await _pump(tester, surface: const Size(1200, 4000));
    expect(find.text('1000 kbps'), findsOneWidget);
  });

  testWidgets('bitrate row shows a real 0 as "0 kbps"', (tester) async {
    await _pump(
      tester,
      track: _withBitrate(0),
      surface: const Size(1200, 4000),
    );
    expect(find.text('0 kbps'), findsOneWidget);
  });

  testWidgets('bitrate row shows "Unknown" when the server does not know it', (
    tester,
  ) async {
    await _pump(
      tester,
      track: _withBitrate(null),
      surface: const Size(1200, 4000),
    );
    expect(find.text('Unknown'), findsOneWidget);
    expect(find.textContaining('kbps'), findsNothing);
  });

  testWidgets('Edit enables fields and Save with no changes shows a notice', (
    tester,
  ) async {
    await _pump(tester);
    await _enterEditMode(tester);

    expect(find.byType(TextField), findsWidgets);
    expect(find.widgetWithText(TextButton, 'Edit'), findsNothing);
    expect(find.widgetWithText(TextButton, 'Cancel'), findsOneWidget);
    expect(find.widgetWithText(TextButton, 'Save'), findsOneWidget);

    await tester.tap(find.widgetWithText(TextButton, 'Save'));
    await tester.pump();
    expect(find.text('No changes to save'), findsOneWidget);
  });

  testWidgets('Cancel exits edit mode and discards pending field edits', (
    tester,
  ) async {
    final db = await _pump(tester);
    await _enterEditMode(tester);
    await tester.enterText(
      find.byKey(const ValueKey('field_title')),
      'New Title',
    );

    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pumpAndSettle();

    expect(find.byType(TextField), findsNothing);
    expect(find.text('New Title'), findsNothing);
    expect(find.widgetWithText(TextButton, 'Edit'), findsOneWidget);

    await _enterEditMode(tester);
    await tester.tap(find.widgetWithText(TextButton, 'Save'));
    await tester.pump();
    expect(find.text('No changes to save'), findsOneWidget);
    expect(await _pending(db), isEmpty);
  });

  testWidgets('editing a field then Save enqueues a db_only edit', (
    tester,
  ) async {
    final db = await _pump(tester);
    await _enterEditMode(tester);
    await tester.enterText(
      find.byKey(const ValueKey('field_title')),
      'New Title',
    );
    await tester.tap(find.widgetWithText(TextButton, 'Save'));
    await tester.pumpAndSettle();

    final rows = await _pending(db);
    expect(rows, hasLength(1));
    expect(rows.single.uuidId, 'u1');
    expect(rows.single.writeMode, 'db_only');
    expect(rows.single.valuesJson, contains('New Title'));
    // Offline in this harness: the user is told it syncs later.
    expect(find.text('Saved — will sync when online'), findsOneWidget);
  });

  testWidgets('a save carries the track revision as its conflict base', (
    tester,
  ) async {
    final db = await _pump(tester, track: _withRevision);
    await _enterEditMode(tester);
    await tester.enterText(find.byKey(const ValueKey('field_title')), 'X');
    await tester.tap(find.widgetWithText(TextButton, 'Save'));
    await tester.pumpAndSettle();
    expect((await _pending(db)).single.baseRevision, 7);
  });

  testWidgets('DB+master Save is gated by the confirmation dialog', (
    tester,
  ) async {
    final db = await _pump(tester);
    await _enterEditMode(tester);
    await tester.enterText(
      find.byKey(const ValueKey('field_title')),
      'New Title',
    );
    await _showMasterSwitch(tester);
    await tester.tap(find.text('Update master file on server'));
    await tester.pump();
    expect(
      find.text(
        'Rewrites tags on the backend server’s disk; may move the file.',
      ),
      findsOneWidget,
    );

    await tester.tap(find.widgetWithText(TextButton, 'Save'));
    await tester.pumpAndSettle();
    expect(find.text('Update the master file on the server?'), findsOneWidget);
    expect(
      find.text(
        'This permanently rewrites the master audio file’s tags on the backend '
        'server’s disk. If the artist or album changed, the server may move '
        'the file. The app cannot undo this.',
      ),
      findsOneWidget,
    );

    await tester.tap(_dialogText('Edit file'));
    await tester.pumpAndSettle();

    final rows = await _pending(db);
    expect(rows, hasLength(1));
    expect(rows.single.writeMode, 'db_and_master');
  });

  testWidgets('cancelling the confirmation dialog does not enqueue', (
    tester,
  ) async {
    final db = await _pump(tester);
    await _enterEditMode(tester);
    await tester.enterText(
      find.byKey(const ValueKey('field_title')),
      'New Title',
    );
    await _showMasterSwitch(tester);
    await tester.tap(find.text('Update master file on server'));
    await tester.pump();
    await tester.tap(find.widgetWithText(TextButton, 'Save'));
    await tester.pumpAndSettle();

    await tester.tap(_dialogText('Cancel'));
    await tester.pumpAndSettle();
    expect(await _pending(db), isEmpty);
  });

  testWidgets('toggling the switch off does not skip the confirm dialog '
      'when db_and_master is already queued for this track', (tester) async {
    final db = await _pump(
      tester,
      seed: (db) => db.customStatement(
        "INSERT INTO pending_edits (uuid_id, values_json, write_mode, "
        "base_revision, status, server_revision, "
        "original_values_json, updated_at) "
        "VALUES ('u1', '{\"title\":\"Queued\"}', 'db_and_master', "
        "5, 'pending', "
        "NULL, '{\"title\":\"Old Title\"}', 0)",
      ),
    );
    await _enterEditMode(tester);
    await _showMasterSwitch(tester);
    await tester.tap(find.text('Update master file on server')); // toggled OFF
    await tester.pump();
    await tester.enterText(
      find.byKey(const ValueKey('field_artist')),
      'New Artist',
    );
    await tester.tap(find.widgetWithText(TextButton, 'Save'));
    await tester.pumpAndSettle();

    expect(find.text('Update the master file on the server?'), findsOneWidget);
    final rows = await _pending(db);
    expect(rows.single.writeMode, 'db_and_master');
  });

  testWidgets('saving with no field changes on a conflicted row must not '
      'silently resolve the conflict', (tester) async {
    final db = await _pump(
      tester,
      seed: (db) => db.customStatement(
        "INSERT INTO pending_edits (uuid_id, values_json, write_mode, "
        "base_revision, status, server_revision, "
        "original_values_json, updated_at) "
        "VALUES ('u1', '{\"title\":\"Mine\"}', 'db_and_master', "
        "5, 'conflicted', 9, "
        "'{\"title\":\"Old Title\"}', 0)",
      ),
    );
    await _enterEditMode(tester);
    await tester.tap(find.widgetWithText(TextButton, 'Save'));
    await tester.pumpAndSettle();
    if (find
        .text('Update the master file on the server?')
        .evaluate()
        .isNotEmpty) {
      await tester.tap(_dialogText('Edit file'));
      await tester.pumpAndSettle();
    }
    final [row, fileWrite] = await db.select(db.pendingEdits).get();
    expect(row.status, 'conflicted');
    expect(row.baseRevision, 5);
    expect((fileWrite.status, fileWrite.valuesJson), ('pending', '{}'));
  });

  testWidgets('Save goes through EditControls', (tester) async {
    final fake = _FakeEdits();
    await pumpApp(
      tester,
      const GetInfoPage(track: _track),
      overrides: [
        appInfoProvider.overrideWith((ref) async => defaultAppInfo()),
        editControlsProvider.overrideWithValue(fake),
      ],
    );
    await tester.pumpAndSettle();
    await _enterEditMode(tester);
    await tester.enterText(find.byKey(const ValueKey('field_title')), 'New');
    await tester.tap(find.widgetWithText(TextButton, 'Save'));
    await tester.pumpAndSettle();
    expect(fake.calls, [
      'hasPendingMasterWrite u1',
      'plan u1 db_only',
      'submit u1 db_only',
    ]);
    expect(find.text('Saved'), findsOneWidget);
  });

  // Save cannot run twice, a failure is told, and Cancel keeps a queued
  // file write visible.
  group('saving', () {
    /// Get Info over a page of its own, so a second close would show.
    Future<void> pumpOverAPage(WidgetTester tester, EditControls edits) async {
      await pumpApp(
        tester,
        const Scaffold(body: Text('Home')),
        overrides: [
          appInfoProvider.overrideWith((ref) async => defaultAppInfo()),
          editControlsProvider.overrideWithValue(edits),
        ],
      );
      final nav = tester.state<NavigatorState>(find.byType(Navigator));
      unawaited(
        nav.push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('Page below')),
          ),
        ),
      );
      await tester.pumpAndSettle();
      unawaited(
        nav.push(
          MaterialPageRoute<void>(
            builder: (_) => const GetInfoPage(track: _track),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    int submits(_FakeEdits edits) =>
        edits.calls.where((c) => c.startsWith('submit')).length;

    testWidgets(
      'while saving, Save gives way to a progress indicator; a double tap '
      'saves once and closes the page once',
      (tester) async {
        final gate = Completer<void>();
        final edits = _FakeEdits(submitGate: gate);
        await pumpOverAPage(tester, edits);
        await _enterEditMode(tester);
        await tester.enterText(
          find.byKey(const ValueKey('field_title')),
          'New',
        );

        await tester.tap(find.widgetWithText(TextButton, 'Save'));
        await tester.pump();
        final again = find.widgetWithText(TextButton, 'Save');
        if (again.evaluate().isNotEmpty) await tester.tap(again);
        await tester.pump();

        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        expect(find.widgetWithText(TextButton, 'Save'), findsNothing);

        gate.complete();
        await tester.pumpAndSettle();
        expect(submits(edits), 1);
        expect(find.text('Saved'), findsOneWidget);
        expect(find.byType(GetInfoPage), findsNothing);
        expect(
          find.text('Page below'),
          findsOneWidget,
          reason: 'the page underneath is not closed',
        );
      },
    );

    testWidgets(
      'a failed save says so; the page stays open and Save works again',
      (tester) async {
        final edits = _FakeEdits(failSubmit: true);
        await pumpOverAPage(tester, edits);
        await _enterEditMode(tester);
        await tester.enterText(
          find.byKey(const ValueKey('field_title')),
          'New',
        );

        await tester.tap(find.widgetWithText(TextButton, 'Save'));
        await tester.pumpAndSettle();
        expect(find.text("Couldn't save the changes."), findsOneWidget);
        expect(find.text('Saved'), findsNothing);
        expect(find.byType(GetInfoPage), findsOneWidget);
        expect(find.byType(CircularProgressIndicator), findsNothing);

        edits.failSubmit = false;
        await tester.tap(find.widgetWithText(TextButton, 'Save'));
        await tester.pumpAndSettle();
        expect(submits(edits), 2);
        expect(find.byType(GetInfoPage), findsNothing);
        expect(find.text('Page below'), findsOneWidget);
      },
    );

    testWidgets(
      'Cancel is off while a save runs; the save submits what was typed',
      (tester) async {
        final plan = Completer<void>();
        final edits = _FakeEdits(planGate: plan);
        await pumpOverAPage(tester, edits);
        await _enterEditMode(tester);
        await tester.enterText(
          find.byKey(const ValueKey('field_title')),
          'New',
        );

        await tester.tap(find.widgetWithText(TextButton, 'Save'));
        await tester.pump();
        final cancel = tester.widget<TextButton>(
          find.widgetWithText(TextButton, 'Cancel'),
        );
        expect(cancel.onPressed, isNull, reason: 'Cancel waits for the save');
        await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
        await tester.pump();

        plan.complete();
        await tester.pumpAndSettle();
        expect(edits.submitted, hasLength(1));
        expect(edits.submitted.single.values, {'title': 'New'});
        expect(find.text('Saved'), findsOneWidget);
      },
    );

    testWidgets(
      'Cancel keeps "Update master file on server" on while a file write '
      'is queued',
      (tester) async {
        await _pump(
          tester,
          seed: (db) => db.customStatement(
            "INSERT INTO pending_edits (uuid_id, values_json, write_mode, "
            "base_revision, status, server_revision, original_values_json, "
            "updated_at) VALUES ('u1', '{\"title\":\"Queued\"}', "
            "'db_and_master', 5, 'pending', NULL, "
            "'{\"title\":\"Old Title\"}', 0)",
          ),
        );
        bool switchOn() => tester
            .widget<SwitchListTile>(
              find.widgetWithText(
                SwitchListTile,
                'Update master file on server',
              ),
            )
            .value;

        await _enterEditMode(tester);
        await _showMasterSwitch(tester);
        expect(switchOn(), isTrue);
        await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
        await tester.pumpAndSettle();
        await _enterEditMode(tester);
        await _showMasterSwitch(tester);
        expect(
          switchOn(),
          isTrue,
          reason: 'the queued file write is still queued after Cancel',
        );
      },
    );
  });
}

class _FakeEdits implements EditControls {
  _FakeEdits({this.submitGate, this.planGate, this.failSubmit = false});

  /// When set, planSave waits for it (the outbox read in progress).
  final Completer<void>? planGate;

  /// The edit each submit received.
  final submitted = <MetadataEdit>[];

  /// When set, submit waits for it (a save in progress).
  final Completer<void>? submitGate;

  /// When true, submit throws (a reset, no server binding, a database error).
  bool failSubmit;

  final calls = <String>[];
  @override
  Future<bool> hasPendingMasterWrite(String uuidId) async {
    calls.add('hasPendingMasterWrite $uuidId');
    return false;
  }

  @override
  Future<List<String>> suggestions(String fieldKey, String query) async =>
      const [];
  @override
  Future<EditSavePlan> planSave(
    TrackUI track,
    MetadataEdit edit,
    EditWriteMode mode,
  ) async {
    calls.add('plan ${track.uuidId} ${mode.wire}');
    final gate = planGate;
    if (gate != null) await gate.future;
    return EditSavePlan.ready;
  }

  @override
  Future<EditSubmitted> submit(
    TrackUI track,
    MetadataEdit edit,
    EditWriteMode mode,
  ) async {
    calls.add('submit ${track.uuidId} ${mode.wire}');
    submitted.add(edit);
    final gate = submitGate;
    if (gate != null) await gate.future;
    if (failSubmit) throw StateError('save failed');
    return EditSubmitted.online;
  }

  @override
  Future<void> resolveKeepMine(int entryId) async => calls.add('keep $entryId');
  @override
  Future<void> resolveTakeServer(int entryId) async =>
      calls.add('take $entryId');
  @override
  Future<void> dismissRejected(int entryId) async =>
      calls.add('dismiss $entryId');
}
