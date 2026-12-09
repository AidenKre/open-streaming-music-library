// The rails re-snapshot when Home becomes visible — tab activation, popping
// back to the Home root, app resume. The shell (a view) knows which tab and
// route are showing and forwards "Home's root is / is not what the user
// sees" to the suggestions controller; the controller decides what that
// means.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/ui/browse/browse_pages.dart';
import 'package:frontend/ui/browse_controller.dart';
import 'package:frontend/ui/home/home_suggestions_controller.dart';
import 'package:frontend/ui/session/session_host.dart';
import 'package:frontend/ui/session_controller.dart';
import 'package:frontend/ui/shell/app_shell.dart';

import '../../helpers/test_database.dart';
import '../browse_harness.dart';
import '../fake_home_suggestions_controls.dart';
import '../fake_session_controls.dart';

class _NoBrowse implements BrowseControls {
  @override
  Future<void> refreshLibrary() async {}
}

void main() {
  late AppDatabase db;
  late BrowseHarness h;
  late FakeHomeSuggestionsControls log;

  setUp(() async {
    db = testDatabase();
    h = await BrowseHarness.create(db);
    log = FakeHomeSuggestionsControls();
  });
  tearDown(() async {
    await h.dispose();
  });

  Future<void> pumpShell(WidgetTester tester) async {
    await tester.pumpWidget(
      h.wrap(
        const SessionHost(root: AppShell()),
        overrides: [
          browseControlsProvider.overrideWithValue(_NoBrowse()),
          sessionControlsProvider.overrideWithValue(FakeSessionControls()),
          homeSuggestionsControlsProvider.overrideWith((ref) {
            ref.onDispose(log.dispose);
            return log;
          }),
        ],
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tapTab(WidgetTester tester, String label) async {
    await tester.tap(
      find.descendant(
        of: find.byType(NavigationBar),
        matching: find.text(label),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// Only changes matter: collapse repeats.
  List<bool> transitions() => [
    for (var i = 0; i < log.visible.length; i++)
      if (i == 0 || log.visible[i] != log.visible[i - 1]) log.visible[i],
  ];

  testWidgets('leaving the Home tab hides it; selecting it again shows it', (
    tester,
  ) async {
    await pumpShell(tester);
    log.visible.clear();
    await tapTab(tester, 'Search');
    expect(transitions(), [false]);
    await tapTab(tester, 'Home');
    expect(transitions(), [false, true]);
    await teardownTree(tester);
  });

  testWidgets('a page pushed over Home hides it; back to the root shows it', (
    tester,
  ) async {
    await pumpShell(tester);
    log.visible.clear();
    await tester.tap(find.text('Artists'));
    await tester.pumpAndSettle();
    expect(find.byType(ArtistsBrowsePage), findsOneWidget);
    expect(transitions(), [false]);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(transitions(), [false, true]);
    await teardownTree(tester);
  });

  testWidgets('re-tapping Home over a detail pops to the root and shows it', (
    tester,
  ) async {
    await pumpShell(tester);
    await tester.tap(find.text('Artists'));
    await tester.pumpAndSettle();
    log.visible.clear();
    await tapTab(tester, 'Home');
    expect(find.byType(ArtistsBrowsePage), findsNothing);
    expect(transitions(), [true]);
    await teardownTree(tester);
  });

  testWidgets('the app going to the background hides Home; resuming shows it', (
    tester,
  ) async {
    await pumpShell(tester);
    log.visible.clear();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    expect(transitions(), [false]);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(transitions(), [false, true]);
    await teardownTree(tester);
  });

  testWidgets('resuming on the Search tab does not show Home', (tester) async {
    await pumpShell(tester);
    await tapTab(tester, 'Search');
    log.visible.clear();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(log.visible, isNot(contains(true)));
    await teardownTree(tester);
  });

  testWidgets('an app launched in the background shows Home when resumed', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    addTearDown(
      () => tester.binding.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      ),
    );
    await pumpShell(tester);
    expect(log.visible, isNot(contains(true)));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(transitions().last, isTrue);
    await teardownTree(tester);
  });
}
