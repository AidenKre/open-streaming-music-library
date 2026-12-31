// Retry on the Uploads page. The model says which items offer Retry: a
// `failed` item the server flags retryable; one it does not flag, or whose
// flag is unknown, offers none. Retry is a network action (disabled offline,
// like Cancel). The controller forwards it to the manager and words the
// outcome; the page shows the button and sends the tap to the controller.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart' show StateProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_manager.dart';
import 'package:frontend/services/uploads/uploads_overview.dart';
import 'package:frontend/services/uploads/uploads_overview_provider.dart';
import 'package:frontend/services/uploads/uploads_visibility.dart';
import 'package:frontend/ui/session_controller.dart';
import 'package:frontend/ui/uploads/uploads_controller.dart';
import 'package:frontend/ui/uploads/uploads_page.dart';

import '../../helpers/test_database.dart';
import '../../helpers/upload_intent_record.dart';
import '../../helpers/upload_manager_harness.dart' show overviewOfIntents;
import '../browse_harness.dart';
import '../fake_session_controls.dart';
import '../fake_uploads_controls.dart';

// A file picked on this device (it has the digest): a lost received file
// can be sent again from here (Retry stays for such rows only).
UploadIntentRecord _intent(String state, {String? code, bool? retryable}) =>
    intentRecord(
      'i',
      batchUuid: 'b',
      displayName: 'a.flac',
      state: state,
      lastErrorCode: code,
      lastErrorRetryable: retryable,
      localBindingId: 'bind',
      expectedSha256: 'abc',
    );

UploadRow _row(
  String state, {
  String? code,
  bool? retryable,
  bool online = true,
}) => overviewOfIntents(
  intents: [_intent(state, code: code, retryable: retryable)],
  progress: const {},
  availability: online
      ? UploadsAvailability.available
      : UploadsAvailability.offline,
).rows.single;

class _Manager implements UploadManager {
  final calls = <String>[];
  Exception? error;
  RetryOutcome outcome = RetryOutcome.accepted;
  Completer<void>? gate;

  @override
  Future<RetryOutcome> retry(String itemUuid) async {
    calls.add('retry $itemUuid');
    await gate?.future;
    if (error != null) throw error!;
    return outcome;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void _offeredRows() {
  group('which items offer Retry (model)', () {
    test('a failed item the server flags retryable offers Retry', () {
      final row = _row('failed', code: 'probe_timeout', retryable: true);
      expect(row.offersRetry, isTrue);
      expect(row.canRetry, isTrue);
    });

    for (final (code, retryable) in <(String?, bool?)>[
      ('upload_invalid_audio', false),
      ('probe_timeout', null),
      ('upload_source_missing', null),
      (null, null),
    ]) {
      test('a failed item ($code, flag $retryable) offers no Retry', () {
        expect(
          _row('failed', code: code, retryable: retryable).offersRetry,
          isFalse,
        );
      });
    }

    test('after the server refused a Retry for held archive files the row '
        'offers no Retry and still offers Cancel, though the server had '
        'flagged the failed item retryable', () {
      final refused = _row(
        'failed',
        code: 'upload_archive_children_held',
        retryable: false,
      );
      expect(refused.offersRetry, isFalse);
      expect(refused.canRetry, isFalse);
      expect(refused.canCancel, isTrue);
      // Only the flag decides: left at true it keeps Retry.
      expect(
        _row(
          'failed',
          code: 'upload_archive_children_held',
          retryable: true,
        ).offersRetry,
        isTrue,
      );
    });

    test('other states offer no Retry', () {
      for (final s in [
        'review_ready',
        'imported',
        'expired',
        'cancelled',
        'rejected',
        'needs_reselect',
      ]) {
        expect(
          _row(s, code: 'probe_timeout', retryable: true).offersRetry,
          isFalse,
          reason: s,
        );
      }
    });

    test('offline, Retry is shown but off', () {
      final row = _row(
        'failed',
        code: 'probe_timeout',
        retryable: true,
        online: false,
      );
      expect(row.offersRetry, isTrue);
      expect(row.canRetry, isFalse);
    });
  });
}

void main() {
  _offeredRows();

  group('the controller forwards Retry and words the outcome', () {
    late _Manager manager;
    late ProviderContainer container;
    late NotifierUploadsVisibility visibility;

    setUp(() {
      manager = _Manager();
      visibility = NotifierUploadsVisibility();
      final overview = StateProvider<UploadsOverview?>(
        (ref) => fakeUploadsOverview(const []),
      );
      container = ProviderContainer(
        overrides: [
          uploadManagerProvider.overrideWithValue(manager),
          uploadsVisibilityProvider.overrideWithValue(visibility),
          uploadUsageProvider.overrideWith(NoUploadUsage.new),
          uploadsOverviewProvider.overrideWith((ref) => ref.watch(overview)),
        ],
      );
    });
    tearDown(() {
      container.dispose();
      visibility.dispose();
    });

    UploadsControls create() =>
        container.read(uploadsControllerFactoryProvider)();

    test('accepted: forwarded, nothing to say', () async {
      final c = create();
      await c.retry('i');
      expect(manager.calls, ['retry i']);
      expect(c.notice, isNull);
      c.dispose();
    });

    test('not retryable: the user is told', () async {
      manager.outcome = RetryOutcome.notRetryable;
      final c = create();
      await c.retry('i');
      expect(c.notice?.title, "This file can't be retried.");
      c.dispose();
    });

    test(
      'files of an archive still held: the user is told what to do',
      () async {
        manager.outcome = RetryOutcome.archiveChildrenHeld;
        final c = create();
        await c.retry('i');
        expect(
          c.notice?.title,
          'Some files from this archive are still held on the server. '
          'Cancel the archive, then add it again.',
        );
        c.dispose();
      },
    );

    test('changed meanwhile: the user is told to look again', () async {
      manager.outcome = RetryOutcome.changed;
      final c = create();
      await c.retry('i');
      expect(
        c.notice?.title,
        'This file changed on the server. Check its status and try again.',
      );
      c.dispose();
    });

    test(
      'an item this device has no record of: said so, no Try again',
      () async {
        manager.error = const UploadIntentMissing();
        final c = create();
        await c.retry('i');
        expect(
          c.notice?.title,
          "This file isn't in this device's list of uploads, so nothing "
          'was sent.',
        );
        c.dispose();
      },
    );

    test('a failure is explained, never thrown', () async {
      manager.error = NetworkException('lost', attemptsMade: 1);
      final c = create();
      await c.retry('i');
      expect(c.notice?.title, "Can't reach your server right now.");
      c.dispose();
    });

    test('a second tap while one retry runs sends nothing more', () async {
      manager.gate = Completer<void>();
      final c = create();
      final first = c.retry('i');
      await c.retry('i');
      manager.gate!.complete();
      await first;
      expect(manager.calls, ['retry i']);
      c.dispose();
    });

    // The guard is per file.
    test('a retry of another file while one runs is still sent', () async {
      manager.gate = Completer<void>();
      final c = create();
      final first = c.retry('a');
      final second = c.retry('b');
      // The manager is called before the retry's first suspension.
      expect(manager.calls, ['retry a', 'retry b']);
      manager.gate!.complete();
      await first;
      await second;
      c.dispose();
    });
  });

  group('the page', () {
    late AppDatabase db;
    late BrowseHarness harness;
    late FakeUploadsControls fake;

    setUp(() async {
      db = testDatabase();
      harness = await BrowseHarness.create(db);
      // Before the database closes.
      addTearDown(harness.dispose);
    });

    Future<void> pump(WidgetTester tester, UploadsOverview overview) async {
      tester.view.physicalSize = const Size(800, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      fake = FakeUploadsControls(overview: overview);
      await tester.pumpWidget(
        harness.wrap(
          const UploadsPage(),
          overrides: [
            uploadsControllerFactoryProvider.overrideWithValue(() => fake),
            sessionControlsProvider.overrideWithValue(FakeSessionControls()),
          ],
        ),
      );
      await tester.pump();
    }

    testWidgets('Retry goes to the controller', (tester) async {
      await pump(
        tester,
        fakeUploadsOverview([
          fakeUploadRow('a', name: 'one.flac', retry: true, cancel: true),
        ]),
      );
      expect(find.bySemanticsLabel('Retry one.flac'), findsOneWidget);
      await tester.tap(find.text('Retry'));
      await tester.pump();
      expect(fake.calls, ['retry a']);
      await teardownTree(tester);
    });

    testWidgets('no Retry where the model offers none', (tester) async {
      await pump(
        tester,
        fakeUploadsOverview([
          fakeUploadRow('a', name: 'one.flac', cancel: true),
        ]),
      );
      expect(find.text('Retry'), findsNothing);
      await teardownTree(tester);
    });

    testWidgets('offline, Retry is shown disabled', (tester) async {
      await pump(
        tester,
        fakeUploadsOverview([
          fakeUploadRow('a', name: 'one.flac', retry: true, enabled: false),
        ], availability: UploadsAvailability.offline),
      );
      final button = tester.widget<TextButton>(
        find.ancestor(
          of: find.text('Retry'),
          matching: find.byType(TextButton),
        ),
      );
      expect(button.onPressed, isNull);
      await tester.tap(find.text('Retry'), warnIfMissed: false);
      await tester.pump();
      expect(fake.calls, isEmpty);
      await teardownTree(tester);
    });
  });
}
