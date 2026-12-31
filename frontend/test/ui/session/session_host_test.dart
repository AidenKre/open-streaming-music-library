import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/api_client_provider.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/ui/conversions_page.dart';
import 'package:frontend/ui/navigation/ask_for_destination.dart';
import 'package:frontend/ui/session/session_host.dart';
import 'package:frontend/ui/session_controller.dart';
import 'package:frontend/ui/settings_page.dart';
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/signed_in_app.dart';
import '../../helpers/test_database.dart';
import '../browse_harness.dart';
import '../fake_session_controls.dart';

/// Session-level destinations are pushed above the shell by the
/// session host, from anywhere below it (including nested tab navigators).
void main() {
  late AppDatabase db;
  late BrowseHarness harness;
  late Override noSessionApi;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    noSessionApi = apiClientProvider.overrideWithValue(
      testApiClient(
        '',
        MockClient((_) async => fail('no session: no requests')),
      ),
    );
    db = testDatabase();
    harness = await BrowseHarness.create(db);
    addTearDown(harness.dispose);
  });

  Future<BuildContext> pumpHost(WidgetTester tester) async {
    late BuildContext nested;
    await tester.pumpWidget(
      harness.wrap(
        signedInApp(
          // A nested navigator stands in for a shell tab.
          root: Navigator(
            onGenerateRoute: (_) => MaterialPageRoute<void>(
              builder: (context) {
                nested = context;
                return const Scaffold(body: Text('shell'));
              },
            ),
          ),
        ),
        overrides: [noSessionApi],
      ),
    );
    return nested;
  }

  testWidgets('openSession(SessionDestination.conversions) covers the shell, '
      'back returns', (tester) async {
    final ctx = await pumpHost(tester);
    openSession(ctx, SessionDestination.conversions);
    await tester.pumpAndSettle();
    expect(find.byType(ConversionsPage), findsOneWidget);
    // The shell's tab navigator did not get the route: it sits above it.
    expect(find.text('shell', skipOffstage: false), findsOneWidget);
    expect(find.text('shell'), findsNothing);
    // System back pops the session destination first.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(ConversionsPage), findsNothing);
    expect(find.text('shell'), findsOneWidget);
    await teardownTree(tester);
  });

  // Back dispatch: Escape follows system back's order.
  testWidgets('Escape pops session routes in order, then stops at the shell', (
    tester,
  ) async {
    final ctx = await pumpHost(tester);
    askForDestination(ctx, const OpenSettings());
    await tester.pumpAndSettle();
    expect(find.byType(SettingsPage), findsOneWidget);
    expect(find.text('shell'), findsNothing);
    openSession(ctx, SessionDestination.conversions);
    await tester.pumpAndSettle();
    expect(find.byType(ConversionsPage), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(ConversionsPage), findsNothing);
    expect(find.byType(SettingsPage), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(SettingsPage), findsNothing);
    expect(find.text('shell'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('shell'), findsOneWidget);
    await teardownTree(tester);
  });

  testWidgets('mounting the host activates the session once', (tester) async {
    final fake = FakeSessionControls();
    await tester.pumpWidget(
      harness.wrap(
        signedInApp(root: const Text('shell')),
        overrides: [
          noSessionApi,
          sessionControlsProvider.overrideWithValue(fake),
        ],
      ),
    );
    await tester.pump();
    // Rebuilds don't re-activate (no network work per rebuild).
    await tester.pumpWidget(
      harness.wrap(
        signedInApp(root: const Text('shell again')),
        overrides: [
          noSessionApi,
          sessionControlsProvider.overrideWithValue(fake),
        ],
      ),
    );
    await tester.pump();
    expect(fake.calls, ['activated']);
    await teardownTree(tester);
  });
}
