import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/services/library_sync_status.dart';
import 'package:frontend/services/logout_losses.dart';
import 'package:frontend/services/session_service.dart';
import 'package:frontend/ui/settings_page.dart';
import 'package:frontend/ui/widgets/library_sync_status_view.dart';
import 'package:frontend/ui/widgets/server_blocked_banner.dart';

import 'auth_stage.dart' show buttonCalled, press;
import 'gated_app.dart';

const _unsent = LogoutLosses(
  unsentUploads: 2,
  reviewDrafts: 0,
  unsentReviews: 0,
  unsentCancels: 0,
  unsentDeletions: 0,
  unconfirmedDeletions: 0,
);

void main() {
  _oldSettingsTests();
  _oldBannerTests();
  _oldSyncLineTests();
}

/// Presses the row [title] of the old Settings page.
Future<void> _pressRow(WidgetTester tester, String title) async {
  await tester.scrollUntilVisible(
    find.text(title),
    400,
    scrollable: find.byType(Scrollable).last,
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text(title));
  await tester.pumpAndSettle();
}

Future<void> _answer(GatedApp app, String button) async {
  expect(buttonCalled(button), findsOneWidget);
  await press(app.tester, button);
  await app.tester.pumpAndSettle();
}

void _oldSettingsTests() {
  group('the old Settings page', () {
    testWidgets('Log out asks while work is unsent; Cancel keeps the session, '
        'the confirm closes the app', (tester) async {
      final app = await GatedApp.show(tester, root: const SettingsPage());
      app.service.logoutLosses = _unsent;
      await _pressRow(tester, 'Log out');
      await _answer(app, 'Cancel');
      expect(app.service.calls, isEmpty);
      expect(app.isOpen, isTrue);

      app.thenLaunches(SessionStartKind.logIn);
      await _pressRow(tester, 'Log out');
      await _answer(app, 'Log out and discard');
      expect(app.service.calls, ['logout']);
      expect(app.isOpen, isFalse);
    });

    testWidgets('Disconnect asks once, resets, and leaves no page of the wiped '
        'session', (tester) async {
      final app = await GatedApp.show(tester, root: const SettingsPage());
      await _pressRow(tester, 'Disconnect');
      app.thenLaunches(SessionStartKind.serverAddress);
      await _answer(app, 'Reset and disconnect');
      expect(app.service.calls, ['resetLocalData', 'reloadSession']);
      expect(find.text('Reset and disconnect?'), findsNothing);
      expect(find.byType(SettingsPage), findsNothing);
      expect(app.isOpen, isFalse);
    });
  });
}

void _oldBannerTests() {
  const banner = Scaffold(body: Column(children: [ServerBlockedBanner()]));

  for (final (button, confirm, calls, blockedResets) in [
    ('Reset', 'Reset and reconnect', ['reloadSession'], 1),
    (
      'Disconnect',
      'Reset and disconnect',
      ['resetLocalData', 'reloadSession'],
      0,
    ),
  ]) {
    testWidgets('the old banner\'s $button asks and then resets', (
      tester,
    ) async {
      final app = await GatedApp.show(
        tester,
        root: banner,
        blocked: ServerBlockedReason.differentServer,
      );
      await tester.tap(find.widgetWithText(TextButton, button));
      await tester.pumpAndSettle();
      app.thenLaunches(SessionStartKind.serverAddress);
      await _answer(app, confirm);
      expect(app.service.calls, calls);
      expect(app.service.blockedResets, blockedResets);
      expect(app.isOpen, isFalse);
    });
  }

  testWidgets('the old banner\'s Log in keeps the unsent work', (tester) async {
    final app = await GatedApp.show(
      tester,
      root: banner,
      blocked: ServerBlockedReason.signedOut,
    );
    app.thenLaunches(SessionStartKind.logIn);
    await tester.tap(find.widgetWithText(TextButton, 'Log in'));
    await tester.pumpAndSettle();
    expect(app.service.calls, ['logout keep']);
    expect(app.isOpen, isFalse);
  });
}

void _oldSyncLineTests() {
  testWidgets('the Reset of an old page\'s sync line asks once and resets', (
    tester,
  ) async {
    final app = await GatedApp.show(
      tester,
      root: const Scaffold(body: LibrarySyncStatusView()),
      overrides: [
        syncLineProvider.overrideWithValue(const ServerRestoredLine()),
      ],
    );
    await tester.tap(find.widgetWithText(TextButton, 'Reset…'));
    await tester.pumpAndSettle();
    app.thenLaunches(SessionStartKind.serverAddress);
    await _answer(app, 'Reset and disconnect');
    expect(app.service.calls, ['resetLocalData', 'reloadSession']);
    expect(find.text('Reset and disconnect?'), findsNothing);
    expect(app.isOpen, isFalse);
  });
}
