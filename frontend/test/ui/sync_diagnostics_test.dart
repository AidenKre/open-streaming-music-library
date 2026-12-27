// The summary rows of Settings "Sync & storage".
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/settings/settings.dart';
import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:frontend/models/history_event.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/history/history_diagnostics.dart';
import 'package:frontend/ui/session_controller.dart';
import 'package:frontend/ui/settings_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/signed_in_app.dart';
import '../helpers/test_credentials.dart';
import '../helpers/test_offline.dart';
import 'browse_harness.dart' show teardownTree;
import 'fake_session_controls.dart';

HistoryEventPayload _payload(double seconds) => HistoryEventPayload(
  eventUuid: 'mine',
  kind: 'play',
  entityType: 'track',
  entityRef: 'track-abc',
  occurredAt: 1000,
  secondsPlayed: seconds,
);

final _conflict = (
  local: _payload(30.5),
  server: HistoryServerEvent(payload: _payload(99), revision: 5, receivedAt: 7),
);

Widget _alone(Widget page) => signedInApp(root: page);

void main() {
  Future<void> pump(
    WidgetTester tester,
    HistoryDiagnostics diagnostics, {
    Widget Function(Widget settings) appOf = _alone,
    List<Override> overrides = const [],
  }) async {
    addTearDown(() => teardownTree(tester));
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWith((_) async => prefs),
          credentialStoreTestOverride(),
          offlineModeProvider.overrideWith(() => TestOffline(false)),
          sessionControlsProvider.overrideWithValue(FakeSessionControls()),
          historyDiagnosticsProvider.overrideWith(
            (ref) => Stream.value(diagnostics),
          ),
          ...overrides,
        ],
        child: MaterialApp(
          theme: ThemeData(splashFactory: NoSplash.splashFactory),
          home: appOf(const SettingsPage()),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> scrollTo(WidgetTester tester, String text) async {
    await tester.scrollUntilVisible(
      find.text(text),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
  }

  group('Settings row', () {
    for (final (label, diag, summary) in <(String, HistoryDiagnostics, String)>[
      ('caught up', const HistoryDiagnostics(), 'Up to date'),
      (
        'pending',
        const HistoryDiagnostics(pending: 3),
        '3 events waiting to upload',
      ),
      (
        'held back',
        const HistoryDiagnostics(quarantined: 2),
        '2 events held back',
      ),
      (
        'waiting',
        const HistoryDiagnostics(waitingForServerSupport: true, pending: 4),
        'Waiting for server history support',
      ),
      (
        'conflict',
        HistoryDiagnostics(conflicts: [_conflict]),
        '1 conflict needs your choice',
      ),
      (
        'restored',
        const HistoryDiagnostics(serverRegressed: true, pending: 1),
        'Server history looks restored',
      ),
      (
        'error',
        const HistoryDiagnostics(lastError: 'boom'),
        'Last sync failed',
      ),
      (
        'listen not saved',
        const HistoryDiagnostics(listenError: 'disk full'),
        'A listen could not be saved',
      ),
      (
        'frozen listens',
        const HistoryDiagnostics(frozenListens: 2),
        '2 listens waiting to be saved',
      ),
    ]) {
      testWidgets('summarizes: $label', (tester) async {
        await pump(tester, diag);
        // The list is lazy, and other sections stand above and below.
        await scrollTo(tester, 'Sync & storage');
        expect(find.text('Sync & storage'), findsOneWidget);
        expect(find.text(summary), findsOneWidget);
      });
    }

    testWidgets('each of the four opens the page Sync & storage', (
      tester,
    ) async {
      await pump(
        tester,
        const HistoryDiagnostics(pending: 3),
        appOf: signedInAppWith,
        overrides: [
          syncStorageStateProvider.overrideWithBuild(
            (_, _) => SyncStorageState(parts: const []),
          ),
        ],
      );
      for (final row in const [
        'History sync',
        'Sign-in storage',
        'Uploads',
        'Storage cleanup',
      ]) {
        await scrollTo(tester, row);
        await tester.tap(find.text(row));
        await tester.pumpAndSettle();
        final page = find.byType(SyncStoragePage);
        expect(page, findsOneWidget, reason: row);
        Navigator.of(tester.element(page)).pop();
        await tester.pumpAndSettle();
        expect(page, findsNothing, reason: row);
      }
    });
  });
}
