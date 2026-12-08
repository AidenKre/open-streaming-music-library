import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/services/library_sync_status.dart';
import 'package:frontend/ui/home/home_page.dart';
import 'package:frontend/ui/search_page.dart';
import 'package:frontend/ui/session_controller.dart';
import 'package:frontend/ui/widgets/library_sync_status_view.dart';

import '../../helpers/test_database.dart';
import '../browse_harness.dart';
import '../fake_session_controls.dart';

/// The session host's initial sync has bounded loading / error / Retry
/// feedback on Home and Search.
void main() {
  late AppDatabase db;
  late BrowseHarness h;
  late FakeSessionControls session;

  setUpAll(() {});
  setUp(() async {
    db = testDatabase();
    h = await BrowseHarness.create(db);
    addTearDown(h.dispose);
    session = FakeSessionControls();
  });

  for (final (name, page) in [
    ('Home', const HomePage() as Widget),
    ('Search', const SearchPage()),
  ]) {
    Future<void> pump(
      WidgetTester t,
      LibrarySyncStatus status, {
      String? refusal,
    }) async {
      await t.pumpWidget(
        h.wrap(
          page,
          overrides: [
            librarySyncStatusProvider.overrideWithValue(status),
            librarySyncRefusalProvider.overrideWithValue(refusal),
            sessionControlsProvider.overrideWithValue(session),
          ],
        ),
      );
      await t.pump();
    }

    testWidgets('$name: syncing shows bounded progress', (t) async {
      await pump(t, LibrarySyncStatus.syncing);
      expect(find.text('Syncing your library…'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsWidgets);
      await teardownTree(t);
    });

    testWidgets('$name: failure shows Retry, which goes to the controller', (
      t,
    ) async {
      await pump(t, LibrarySyncStatus.failed);
      expect(find.text("Couldn't sync your library."), findsOneWidget);
      await t.tap(find.widgetWithText(TextButton, 'Retry'));
      expect(session.calls, ['retrySync']);
      await teardownTree(t);
    });

    // The server's own sentence for a refusal it says a retry cannot help
    // (its library folder is not usable), in place of the generic text; the
    // manual Retry stays (once the folder is repaired, trying again helps).
    testWidgets('$name: a refusal the server explained shows its sentence', (
      t,
    ) async {
      const sentence =
          "This account's music folder on the server is not usable. The "
          "server's admin needs to fix it.";
      await pump(t, LibrarySyncStatus.failed, refusal: sentence);
      expect(find.text(sentence), findsOneWidget);
      expect(find.text("Couldn't sync your library."), findsNothing);
      await t.tap(find.widgetWithText(TextButton, 'Retry'));
      expect(session.calls, ['retrySync']);
      await teardownTree(t);
    });

    // A restored server shows its text; Reset… in place of Retry opens the
    // existing "Reset and disconnect?" sheet. The app never resets on its
    // own: declining changes nothing.
    testWidgets('$name: a restored server shows its text and Reset…, which '
        'opens the reset sheet; Cancel changes nothing', (t) async {
      session.lossSummaries = const ['2 unsent history events'];
      await pump(t, LibrarySyncStatus.serverRestored);
      expect(
        find.text(
          "The server's library looks restored from an older "
          "backup. This device can't sync with it until it is reset.",
        ),
        findsOneWidget,
      );
      expect(find.text("Couldn't sync your library."), findsNothing);
      expect(find.widgetWithText(TextButton, 'Retry'), findsNothing);
      await t.tap(find.widgetWithText(TextButton, 'Reset…'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 400));
      expect(find.text('Reset and disconnect?'), findsOneWidget);
      expect(find.textContaining('2 unsent history events'), findsOneWidget);
      await t.tap(find.text('Cancel'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 400));
      expect(find.text('Reset and disconnect?'), findsNothing);
      expect(session.calls, isEmpty);
      await teardownTree(t);
    });

    testWidgets('$name: a restored server: confirming the sheet disconnects', (
      t,
    ) async {
      await pump(t, LibrarySyncStatus.serverRestored);
      await t.tap(find.widgetWithText(TextButton, 'Reset…'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 400));
      await t.tap(find.widgetWithText(FilledButton, 'Reset and disconnect'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 400));
      expect(session.calls, ['disconnect']);
      await teardownTree(t);
    });

    testWidgets('$name: a double tap on Reset… opens one sheet', (t) async {
      session.lossSummariesGate = Completer<List<String>>();
      await pump(t, LibrarySyncStatus.serverRestored);
      await t.tap(find.widgetWithText(TextButton, 'Reset…'));
      await t.pump();
      await t.tap(find.widgetWithText(TextButton, 'Reset…'));
      await t.pump();
      session.lossSummariesGate!.complete(const []);
      await t.pump();
      await t.pump(const Duration(milliseconds: 400));
      expect(find.text('Reset and disconnect?'), findsOneWidget);
      await t.tap(find.text('Cancel'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 400));
      expect(find.text('Reset and disconnect?'), findsNothing);
      // Usable again once the sheet closed.
      session.lossSummariesGate = null;
      await t.tap(find.widgetWithText(TextButton, 'Reset…'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 400));
      expect(find.text('Reset and disconnect?'), findsOneWidget);
      await t.tap(find.text('Cancel'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 400));
      await teardownTree(t);
    });

    testWidgets('$name: idle shows nothing', (t) async {
      await pump(t, LibrarySyncStatus.idle);
      expect(find.textContaining('sync your library'), findsNothing);
      expect(find.textContaining('Syncing'), findsNothing);
      await teardownTree(t);
    });
  }

  testWidgets('showProgress false shows nothing while syncing', (t) async {
    await t.pumpWidget(
      h.wrap(
        const Scaffold(body: LibrarySyncStatusView(showProgress: false)),
        overrides: [
          librarySyncStatusProvider.overrideWithValue(
            LibrarySyncStatus.syncing,
          ),
          librarySyncRefusalProvider.overrideWithValue(null),
          sessionControlsProvider.overrideWithValue(session),
        ],
      ),
    );
    await t.pump();
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.text('Syncing your library…'), findsNothing);
    await teardownTree(t);
  });

  testWidgets('the default still shows the bar while syncing', (t) async {
    await t.pumpWidget(
      h.wrap(
        const Scaffold(body: LibrarySyncStatusView()),
        overrides: [
          librarySyncStatusProvider.overrideWithValue(
            LibrarySyncStatus.syncing,
          ),
          librarySyncRefusalProvider.overrideWithValue(null),
          sessionControlsProvider.overrideWithValue(session),
        ],
      ),
    );
    await t.pump();
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(find.text('Syncing your library…'), findsOneWidget);
    await teardownTree(t);
  });

  test('Home registers the status right after the search header', () {
    final order = HomeSectionIds.order;
    expect(
      order.indexOf(HomeSectionIds.syncStatus),
      order.indexOf(HomeSectionIds.search) + 1,
    );
  });
}
