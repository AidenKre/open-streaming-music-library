import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/features/artist/artist.dart';
import 'package:frontend/features/player/player.dart';
import 'package:frontend/models/ui/artist_ui.dart';
import 'package:frontend/repositories/browse_repository.dart';
import 'package:frontend/ui/home/home_page.dart';
import 'package:frontend/ui/home/home_suggestions_controller.dart';
import 'package:frontend/ui/navigation/library_routes.dart';
import 'package:frontend/ui/search_page.dart';
import 'package:frontend/ui/session_controller.dart';
import 'package:frontend/ui/shell/frame_banner_column.dart';
import 'package:frontend/ui/shell/frame_tabs.dart';
import 'package:frontend/ui/shell/shell_chrome.dart';
import 'package:frontend/ui/widgets/list_status_message.dart';
import 'package:frontend/ui/widgets/track_tile.dart';

import '../../helpers/frame_parts.dart';
import '../../helpers/library_seed.dart' show SeedTrack, seedLibrary;
import '../../helpers/reduced_motion.dart';
import '../../helpers/signed_in_app.dart';
import '../../helpers/test_database.dart';
import '../browse_harness.dart';
import '../design/print_stage.dart' show useScreen;
import '../fake_home_suggestions_controls.dart';
import '../fake_session_controls.dart';
import 'app_frame_stage.dart' show setWindow;

/// Sheets above the chrome, safe areas counted once, stable bottom bars,
/// snackbars above the chrome, tiny windows, status text.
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
        artist: 'Ann',
        albumId: 10,
        album: 'Air',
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
    Size? size,
    double textScale = 1,
  }) async {
    reduceMotion(tester);
    if (size != null) useScreen(tester, size: size, pixelRatio: 1);
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(
      h.wrap(
        signedInApp(),
        overrides: [
          sessionControlsProvider.overrideWithValue(FakeSessionControls()),
          homeSuggestionsControlsProvider.overrideWith((ref) {
            final fake = FakeHomeSuggestionsControls();
            ref.onDispose(fake.dispose);
            return fake;
          }),
        ],
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> showPlayer(WidgetTester tester) async {
    final track = await tester.runAsync(
      () => BrowseRepository(db).getTrack('d1'),
    );
    h.audio.showTrack(track!);
    await tester.pumpAndSettle();
  }

  testWidgets('a row menu opened in a tab sits above the chrome; every '
      'entry is tappable', (tester) async {
    await pumpShell(tester, size: const Size(400, 800));
    await showPlayer(tester);
    await tester.tap(find.text('Tracks'));
    await tester.pumpAndSettle();
    final row = find.ancestor(
      of: find.text('Kept Song'),
      matching: find.byType(TrackTile),
    );
    await tester.tap(
      find.descendant(of: row, matching: find.byIcon(Icons.more_vert)),
    );
    await tester.pumpAndSettle();
    for (final entry in [
      'Play Next',
      'Add to Queue',
      'Delete download',
      'Get Info',
    ]) {
      expect(find.text(entry).hitTestable(), findsOneWidget, reason: entry);
    }
    expect(
      frameTab('Home').hitTestable(),
      findsNothing,
      reason: 'the modal barrier covers the chrome too',
    );
    await teardownTree(tester);
  });

  testWidgets('the bottom stack counts only the bottom safe area', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1; // padding below is physical pixels
    addTearDown(tester.view.resetDevicePixelRatio);
    tester.view.padding = const FakeViewPadding(top: 47, bottom: 34);
    addTearDown(tester.view.resetPadding);
    await pumpShell(tester, size: const Size(390, 844));
    final window = tester.view.physicalSize.height;
    expect(tester.getRect(find.byType(FrameTabs)).bottom, window - 34);
    expect(topOfFrameBottom(tester), window - 34 - 56 - 56);
    await teardownTree(tester);
  });

  testWidgets('pushing and popping a route keeps the bottom stack', (
    tester,
  ) async {
    await pumpShell(tester);
    final before = tester.element(find.byType(FrameTabs));
    openArtistDetail(
      tester.element(find.byType(HomePage)),
      const ArtistUI(id: 1, name: 'Ann'),
    );
    await tester.pumpAndSettle();
    expect(find.byType(ArtistPage), findsOneWidget);
    expect(tester.element(find.byType(FrameTabs)), same(before));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(ArtistPage), findsNothing);
    expect(tester.element(find.byType(FrameTabs)), same(before));
    await teardownTree(tester);
  });

  testWidgets('a snackbar from tab content shows above the chrome', (
    tester,
  ) async {
    await pumpShell(tester);
    await showPlayer(tester);
    ScaffoldMessenger.of(
      tester.element(find.byType(HomePage)),
    ).showSnackBar(const SnackBar(content: Text('Saved')));
    await tester.pumpAndSettle();
    // The visible bar (the SnackBar widget also spans its inset margin).
    final bar = tester.getRect(
      find
          .descendant(
            of: find.byType(SnackBar),
            matching: find.byType(Material),
          )
          .first,
    );
    expect(find.byType(SnackBar), findsOneWidget);
    expect(bar.bottom, lessThanOrEqualTo(topOfFrameBottom(tester) + 0.5));
    await teardownTree(tester);
  });

  testWidgets('on a tiny window the bottom stack leaves the top bar '
      'reachable', (tester) async {
    await pumpShell(tester, size: const Size(800, 260), textScale: 2);
    await showPlayer(tester);
    expect(find.byTooltip('Settings').hitTestable(), findsOneWidget);
    final bar = tester.getRect(frameTopBar);
    expect(topOfFrameBottom(tester), greaterThanOrEqualTo(bar.bottom - 0.5));
    await teardownTree(tester);
  });

  testWidgets('Home keeps the side safe areas', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    tester.view.padding = const FakeViewPadding(left: 44, right: 44);
    addTearDown(tester.view.resetPadding);
    await pumpShell(tester);
    final entry = tester.getRect(
      find
          .ancestor(of: find.text('Artists'), matching: find.byType(Card))
          .first,
    );
    expect(entry.left, greaterThanOrEqualTo(44));
    await teardownTree(tester);
  });

  testWidgets('the chrome\'s scroll views are not primary', (tester) async {
    await pumpShell(tester);
    final scrolls = tester.widgetList<SingleChildScrollView>(
      find.descendant(
        of: find.byType(FrameBannerColumn),
        matching: find.byType(SingleChildScrollView),
      ),
    );
    expect(scrolls, isNotEmpty);
    expect(scrolls.every((s) => s.primary == false), isTrue);
    await teardownTree(tester);
  });

  testWidgets('an empty-state message sits above the chrome', (tester) async {
    await pumpShell(tester, size: const Size(800, 420));
    await tester.tap(find.text('Tracks'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextField, 'Search tracks'),
      'zzz',
    );
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    final msg = tester.getRect(find.text('No tracks match "zzz".'));
    final chromeTop = topOfFrameBottom(tester);
    final area = tester.getRect(find.byType(ListStatusMessage));
    expect(msg.bottom, lessThanOrEqualTo(chromeTop));
    expect((msg.center.dy - (area.top + chromeTop) / 2).abs(), lessThan(2));
    await teardownTree(tester);
  });

  // Inside Search's padded feed the message is not padded by the chrome
  // again.
  testWidgets('Search no-match message: chrome insets applied once', (
    tester,
  ) async {
    await pumpShell(tester);
    await tapFrameTab(tester, 'Search');
    await tester.enterText(find.byType(TextField).hitTestable(), 'Nope');
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    final msg = tester.getRect(find.text('No results match "Nope".'));
    final feedTop = tester
        .getTopLeft(find.byType(CustomScrollView).hitTestable().first)
        .dy;
    // ListStatusMessage's own padding is 32; no extra top-bar inset.
    expect(msg.top - feedTop, lessThan(32 + 24));
    await teardownTree(tester);
  });

  testWidgets('a window resize and a safe-area change keep the insets right', (
    tester,
  ) async {
    await pumpShell(tester);
    h.offline.set(true);
    final home = find.byType(HomePage);
    void expectToldWhatCoversIt() {
      final covered = tester.getRect(home).bottom - topOfFrameBottom(tester);
      final insets = ShellChromeInsets.of(tester.element(home));
      expect(insets.bottom, closeTo(covered, 0.1));
      expect(insets.top, 0);
    }

    for (final size in [const Size(420, 900), const Size(1400, 700)]) {
      setWindow(tester, size);
      await tester.pumpAndSettle();
      expectToldWhatCoversIt();
      setWindow(
        tester,
        size,
        safeArea: const EdgeInsets.only(top: 40, bottom: 30),
      );
      await tester.pumpAndSettle();
      expectToldWhatCoversIt();
      expect(tester.getRect(frameTopBar).top, 40);
      final bars = size.width < 1000 ? 56 + 56 : 62;
      expect(
        topOfFrameBottom(tester) +
            tester.getSize(find.byType(FrameBannerColumn)).height,
        size.height - 30 - bars,
      );
    }
    await teardownTree(tester);
  });

  // Side safe areas on Search and on the bottom stack; a snackbar sits just
  // above a soft keyboard.
  testWidgets('Search and the bottom stack keep the side safe areas', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    tester.view.padding = const FakeViewPadding(left: 44, right: 44);
    addTearDown(tester.view.resetPadding);
    await pumpShell(tester, size: const Size(390, 844));
    await showPlayer(tester);
    expect(
      tester.getRect(find.byType(MiniPlayerSection)).left,
      greaterThanOrEqualTo(44),
    );
    await tapFrameTab(tester, 'Search');
    final field = tester.getRect(
      find.descendant(
        of: find.byType(SearchPage),
        matching: find.byType(TextField),
      ),
    );
    expect(field.left, greaterThanOrEqualTo(44));
    await teardownTree(tester);
  });

  testWidgets('a snackbar shown with the keyboard up sits above it', (
    tester,
  ) async {
    await pumpShell(tester, size: const Size(800, 600));
    tester.view.viewInsets = const FakeViewPadding(bottom: 100);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    ScaffoldMessenger.of(
      tester.element(find.byType(HomePage)),
    ).showSnackBar(const SnackBar(content: Text('Saved')));
    await tester.pumpAndSettle();
    final bar = tester.getRect(
      find
          .descendant(
            of: find.byType(SnackBar),
            matching: find.byType(Material),
          )
          .first,
    );
    expect(bar.bottom, lessThanOrEqualTo(500));
    expect(
      bar.bottom,
      greaterThan(500 - 40),
      reason: 'just above the keyboard, not a stale stack height above it',
    );
    await teardownTree(tester);
  });
}
