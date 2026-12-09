import 'package:frontend/services/session_service.dart'
    show ServerBlockedReason;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/repositories/browse_repository.dart';
import 'package:frontend/ui/browse/browse_pages.dart';
import 'package:frontend/ui/home/home_page.dart';
import 'package:frontend/ui/session/session_host.dart';
import 'package:frontend/ui/session_controller.dart';
import 'package:frontend/ui/shell/app_shell.dart';
import 'package:frontend/ui/shell/shell_chrome.dart';
import 'package:frontend/ui/widgets/mini_player.dart';
import 'package:frontend/ui/widgets/offline_banner.dart';
import 'package:frontend/ui/widgets/server_blocked_banner.dart';

import '../../helpers/test_database.dart';
import '../browse_harness.dart';
import '../fake_session_controls.dart';
import '../../helpers/library_seed.dart' show SeedTrack, seedLibrary;

/// A full-height shell body with overlay chrome whose MEASURED size every
/// nested surface gets as insets.
void main() {
  late AppDatabase db;
  late BrowseHarness h;

  setUp(() async {
    db = testDatabase(closeAtEnd: false);
    await seedLibrary(db, const [
      SeedTrack(
        uuid: 'd1',
        title: 'Kept Song',
        artistId: 1,
        artist: 'Downloaded Artist',
        albumId: 10,
        album: 'Kept Album',
        downloaded: true,
      ),
    ]);
    h = await BrowseHarness.create(db);
  });

  tearDown(() async {
    await db.close();
    await h.dispose();
  });

  Future<void> pumpShell(
    WidgetTester tester, {
    FakeSessionControls? session,
  }) async {
    await tester.pumpWidget(
      h.wrap(
        const SessionHost(root: AppShell()),
        overrides: [
          sessionControlsProvider.overrideWithValue(
            session ?? FakeSessionControls(),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();
  }

  EdgeInsets homeInsets(WidgetTester tester) => ShellChromeInsets.of(
    tester.element(find.byType(HomePage, skipOffstage: false)),
  );
  double heightOf(WidgetTester tester, Finder f) => tester.getSize(f).height;

  testWidgets('content runs the full height under the chrome', (tester) async {
    await pumpShell(tester);
    expect(
      heightOf(tester, find.byType(IndexedStack)),
      heightOf(tester, find.byType(AppShell)),
    );
    await teardownTree(tester);
  });

  testWidgets('Home gets the measured top bar and bottom stack as insets', (
    tester,
  ) async {
    await pumpShell(tester);
    final insets = homeInsets(tester);
    expect(insets.top, heightOf(tester, find.byKey(AppShell.topBarKey)));
    expect(
      insets.bottom,
      heightOf(tester, find.byKey(AppShell.bottomStackKey)),
    );
    expect(insets.bottom, greaterThan(0));
    await teardownTree(tester);
  });

  testWidgets('the mini player appearing grows the bottom inset by its '
      'laid-out height', (tester) async {
    await pumpShell(tester);
    final before = homeInsets(tester).bottom;
    final track = await tester.runAsync(
      () => BrowseRepository(db).getTrack('d1'),
    );
    h.audio.showTrack(track!);
    await tester.pumpAndSettle();
    expect(
      homeInsets(tester).bottom,
      closeTo(before + heightOf(tester, find.byType(MiniPlayer)), 0.01),
    );
    expect(
      homeInsets(tester).bottom,
      heightOf(tester, find.byKey(AppShell.bottomStackKey)),
    );
    await teardownTree(tester);
  });

  // The floating bar hides under a pushed route, but the root keeps its top
  // inset (it is covered anyway) so it does not jump when it reappears.
  testWidgets('the bar hides under a pushed route; the root keeps its top '
      'inset', (tester) async {
    await pumpShell(tester);
    final top = homeInsets(tester).top;
    expect(top, greaterThan(0));
    await tester.tap(find.text('Artists'));
    await tester.pumpAndSettle();
    expect(find.byType(ArtistsBrowsePage), findsOneWidget);
    expect(find.byKey(AppShell.topBarKey), findsNothing);
    expect(homeInsets(tester).top, top);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.byKey(AppShell.topBarKey), findsOneWidget);
    expect(homeInsets(tester).top, top);
    await teardownTree(tester);
  });

  testWidgets('a soft keyboard hides the bottom stack (bottom inset 0)', (
    tester,
  ) async {
    await pumpShell(tester);
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    expect(find.byKey(AppShell.bottomStackKey), findsNothing);
    expect(homeInsets(tester).bottom, 0);
    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
    expect(find.byKey(AppShell.bottomStackKey), findsOneWidget);
    expect(homeInsets(tester).bottom, greaterThan(0));
    await teardownTree(tester);
  });

  // Blocked behaves as offline, but says why and offers the way out instead
  // of the generic offline banner.
  testWidgets('a blocked session shows its banner instead of the offline one', (
    tester,
  ) async {
    final session = FakeSessionControls()
      ..serverBlocked = ServerBlockedReason.differentServer;
    await pumpShell(tester, session: session);
    h.offline.set(true);
    await tester.pumpAndSettle();
    final stack = find.byKey(AppShell.bottomStackKey);
    expect(
      find.descendant(of: stack, matching: find.byType(ServerBlockedBanner)),
      findsOneWidget,
    );
    expect(find.textContaining('Different server'), findsOneWidget);
    expect(find.byType(OfflineBanner), findsNothing);

    session.setBlocked(ServerBlockedReason.none);
    await tester.pumpAndSettle();
    expect(find.textContaining('Different server'), findsNothing);
    expect(find.byType(OfflineBanner), findsOneWidget);
    await teardownTree(tester);
  });

  // Signed out behaves as offline too, with its own banner.
  testWidgets('a signed-out session shows its banner instead of the offline '
      'one', (tester) async {
    final session = FakeSessionControls()
      ..serverBlocked = ServerBlockedReason.signedOut;
    await pumpShell(tester, session: session);
    h.offline.set(true);
    await tester.pumpAndSettle();
    expect(find.textContaining('Signed out'), findsOneWidget);
    expect(find.byType(OfflineBanner), findsNothing);
    await teardownTree(tester);
  });
}
