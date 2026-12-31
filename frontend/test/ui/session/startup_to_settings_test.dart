import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/api_client_provider.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/features/auth/auth.dart';
import 'package:frontend/services/local_reset_service.dart';
import 'package:frontend/services/session_service.dart';
import 'package:frontend/ui/browse/browse_pages.dart';
import 'package:frontend/ui/home/home_page.dart';
import 'package:frontend/ui/session_controller.dart';
import 'package:frontend/ui/settings_page.dart';
import 'package:frontend/ui/shell/signed_in_frame.dart';
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../features/auth/view/auth_stage.dart' show buttonCalled;
import '../../helpers/fake_session_service.dart';
import '../../helpers/library_seed.dart' show SeedTrack, seedLibrary;
import '../../helpers/signed_in_app.dart';
import '../../helpers/test_credentials.dart';
import '../../helpers/test_database.dart';
import '../browse_harness.dart';

/// Real sign-in gate -> session host -> signed-in frame -> top-bar Settings ->
/// Disconnect (not only a globally overridden harness).
void main() {
  late AppDatabase db;
  late BrowseHarness harness;
  late FakeSessionService service;
  late Override noSessionApi;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    noSessionApi = apiClientProvider.overrideWithValue(
      testApiClient(
        '',
        MockClient((_) async => fail('no session: no requests')),
      ),
    );
    db = testDatabase(closeAtEnd: false);
    harness = await BrowseHarness.create(db);
  });

  tearDown(() async {
    await harness.dispose();
    await db.close();
  });

  Future<void> pumpLiveApp(WidgetTester tester) async {
    await tester.pumpWidget(
      harness.wrap(
        signInGate(),
        overrides: [
          noSessionApi,
          credentialStoreTestOverride(),
          sessionServiceProvider.overrideWith(
            (ref) => service = FakeSessionService(
              start: const SessionStart(SessionStartKind.online),
            ),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(SignedInFrame), findsOneWidget);
    // The mounted session host reaches the model through the controller.
    expect(service.activations, 1);
  }

  Future<void> openSettingsAndConfirmDisconnect(WidgetTester tester) async {
    await tester.tap(find.byTooltip('Settings').hitTestable().first);
    await tester.pumpAndSettle();
    expect(find.byType(SettingsPage), findsOneWidget);
    final list = find.byType(Scrollable).last;
    await tester.scrollUntilVisible(
      find.text('Disconnect'),
      400,
      scrollable: list,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Disconnect'));
    await tester.pumpAndSettle();
    await tester.tap(buttonCalled('Reset and disconnect'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  testWidgets('Disconnect from session Settings ends the session and its '
      'routes', (tester) async {
    await pumpLiveApp(tester);
    await openSettingsAndConfirmDisconnect(tester);
    expect(service.resets, 1);
    expect(find.byType(AuthPages), findsOneWidget);
    expect(find.byType(SettingsPage), findsNothing);
    expect(find.byType(SignedInFrame), findsNothing);
    await teardownTree(tester);
  });

  testWidgets('a failed reset is shown honestly before leaving', (
    tester,
  ) async {
    await pumpLiveApp(tester);
    // A wipe step failed (data left behind); quiesce-only issues are not
    // shown.
    service.resetFailure = LocalResetException([
      LocalResetFailure(
        int,
        StateError('wipe failed'),
        StackTrace.empty,
        participant: Object(),
      ),
    ]);
    await openSettingsAndConfirmDisconnect(tester);
    expect(find.text('Some local data could not be cleared.'), findsOneWidget);
    await tester.tap(buttonCalled('OK'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(AuthPages), findsOneWidget);
    await teardownTree(tester);
  });

  // A sheet on the session navigator closes with the session (no stranded
  // modal over the login page).
  testWidgets('disconnect with a card menu sheet open ends the sheet too', (
    tester,
  ) async {
    await seedLibrary(db, const [
      SeedTrack(
        uuid: 'u1',
        title: 'Song',
        artistId: 1,
        artist: 'Ann',
        albumId: 2,
        album: 'Air',
      ),
    ]);
    await pumpLiveApp(tester);
    await tester.tap(find.text('Artists').hitTestable());
    await tester.pumpAndSettle();
    await tester.longPress(find.text('Ann').hitTestable());
    await tester.pumpAndSettle();
    expect(find.text('Play Next'), findsOneWidget);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(AuthGate)),
    );
    unawaited(container.read(sessionControlsProvider).disconnect());
    await tester.pumpAndSettle();
    await tester.tap(buttonCalled('Reset and disconnect'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(AuthPages), findsOneWidget);
    expect(find.text('Play Next'), findsNothing);
    expect(service.resets, 1);
    await teardownTree(tester);
  });

  // The tab detail is reached from the root of the Library tab; Escape
  // follows the same dispatch. Both inputs run the whole sequence.
  for (final (name, back) in [
    ('system back', (WidgetTester t) => t.binding.handlePopRoute()),
    ('Escape', (WidgetTester t) => t.sendKeyEvent(LogicalKeyboardKey.escape)),
  ]) {
    testWidgets('$name: session route, then tab detail, then stays at the '
        'shell root', (tester) async {
      await seedLibrary(db, const [
        SeedTrack(
          uuid: 'u1',
          title: 'Song',
          artistId: 1,
          artist: 'Ann',
          albumId: 2,
          album: 'Air',
        ),
      ]);
      await pumpLiveApp(tester);
      Future<void> goBack() async {
        await back(tester);
        await tester.pumpAndSettle();
      }

      // Session destination stack: Settings -> Conversions.
      await tester.tap(find.byTooltip('Settings').hitTestable().first);
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Conversions'),
        200,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.tap(find.text('Conversions'));
      await tester.pumpAndSettle();
      await goBack();
      expect(
        find.byType(SettingsPage),
        findsOneWidget,
        reason: 'back -> Settings',
      );
      await goBack();
      expect(find.byType(SettingsPage), findsNothing, reason: 'back -> shell');
      // The Library tab: its root -> artist detail.
      await tester.tap(find.text('Artists').hitTestable());
      await tester.pumpAndSettle();
      await tester.tap(find.text('Ann').hitTestable());
      await tester.pumpAndSettle();
      expect(find.text('Air').hitTestable(), findsOneWidget);
      await goBack();
      expect(
        find.text('Air').hitTestable(),
        findsNothing,
        reason: 'back -> the root of the tab',
      );
      expect(find.text('Ann').hitTestable(), findsOneWidget);
      // At the root of a tab, back leaves the frame and the tab in place.
      await goBack();
      expect(find.byType(SignedInFrame), findsOneWidget);
      expect(find.byType(ArtistsBrowsePage), findsOneWidget);
      expect(find.byType(HomePage), findsNothing);
      await teardownTree(tester);
    });
  }
}
