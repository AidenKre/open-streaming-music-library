import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/features/player/player.dart';
import 'package:frontend/models/ui/album_ui.dart';
import 'package:frontend/repositories/browse_repository.dart';
import 'package:frontend/services/edit_outbox.dart';
import 'package:frontend/services/stale_downloads_provider.dart';
import 'package:frontend/ui/feed/feed.dart';
import 'package:frontend/ui/home/home_page.dart';
import 'package:frontend/ui/navigation/library_routes.dart';
import 'package:frontend/ui/session_controller.dart';
import 'package:frontend/ui/shell/shell_banner_region.dart';
import 'package:frontend/ui/widgets/stale_downloads_banner.dart';

import '../../helpers/frame_parts.dart';
import '../../helpers/library_seed.dart' show SeedTrack, seedLibrary;
import '../../helpers/reduced_motion.dart';
import '../../helpers/signed_in_app.dart';
import '../../helpers/test_database.dart';
import '../browse_harness.dart';
import '../design/buttons.dart' show buttonNamed;
import '../fake_session_controls.dart';

void _expectBackAboveTheBars(WidgetTester tester) {
  final back = buttonNamed('Back').hitTestable();
  expect(back, findsOneWidget);
  expect(
    topOfFrameBottom(tester),
    greaterThanOrEqualTo(tester.getRect(back).bottom - 0.5),
  );
}

/// Short viewport: the banner region is capped at 30% of the body, scrolls,
/// and says how many notifications it holds; the player and navigation stay
/// reachable; tiny windows scroll instead of overflow.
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
    required Size size,
    double textScale = 1,
    bool banners = true,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final track = await tester.runAsync(
      () => BrowseRepository(db).getTrack('d1'),
    );
    await tester.pumpWidget(
      h.wrap(
        signedInApp(),
        offline: banners,
        overrides: [
          sessionControlsProvider.overrideWithValue(FakeSessionControls()),
          if (banners) ...[
            pendingEditCountsProvider.overrideWith(
              (ref) => Stream.value((pending: 2, conflicted: 1, rejected: 0)),
            ),
            staleDownloadsProvider.overrideWith(
              (ref) => Stream.value([track!]),
            ),
          ],
        ],
      ),
    );
    h.audio.showTrack(track!);
    await tester.pumpAndSettle();
  }

  testWidgets('short window: banners capped at 30% with a count; player and '
      'navigation reachable; every banner action reachable', (tester) async {
    // 330 pt: the three banners (~108 pt) exceed the 99-pt cap.
    await pumpShell(tester, size: const Size(800, 330));
    expect(tester.takeException(), isNull);
    final region = find.byType(ShellBannerRegion);
    expect(tester.getSize(region).height, lessThanOrEqualTo(330 * 0.3 + 0.5));
    expect(find.text('Notifications (3)'), findsOneWidget);
    expect(frameTab('Home').hitTestable(), findsOneWidget);
    expect(find.byType(MiniPlayerSection).hitTestable(), findsOneWidget);
    // The stale banner's Review is inside the region: scroll to it.
    final review = find.descendant(
      of: find.byType(StaleDownloadsBanner),
      matching: find.text('Review'),
    );
    await tester.scrollUntilVisible(
      review,
      20,
      scrollable: find.descendant(
        of: region,
        matching: find.byType(Scrollable),
      ),
    );
    await tester.tap(review);
    await tester.pumpAndSettle();
    expect(find.text('Downloads changed on the server'), findsOneWidget);
    await teardownTree(tester);
  });

  testWidgets('tall window: banners not capped, no notifications label', (
    tester,
  ) async {
    await pumpShell(tester, size: const Size(800, 1200));
    expect(find.textContaining('Notifications ('), findsNothing);
    expect(find.text('Review').hitTestable(), findsNWidgets(2));
    await teardownTree(tester);
  });

  testWidgets('Search remains usable with a landscape soft keyboard', (
    tester,
  ) async {
    await pumpShell(tester, size: const Size(800, 400), banners: false);
    await tapFrameTab(tester, 'Search');
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pumpAndSettle();
    final error = tester.takeException();
    final fieldIsReachable = find
        .byType(TextField)
        .hitTestable()
        .evaluate()
        .length;
    final resultsHeight = tester.getSize(find.byType(SectionedFeedView)).height;
    await tester.enterText(find.byType(TextField), 'needle');
    tester.view.viewInsets = const FakeViewPadding();
    await tester.pumpAndSettle();
    final query = tester
        .widget<TextField>(find.byType(TextField))
        .controller!
        .text;
    final navigationRestored = frameTab(
      'Search',
    ).hitTestable().evaluate().isNotEmpty;
    await teardownTree(tester);
    expect(error, isNull);
    expect(fieldIsReachable, 1);
    expect(resultsHeight, greaterThan(0), reason: 'results retain a viewport');
    expect(query, 'needle');
    expect(navigationRestored, isTrue);
  });

  testWidgets('a snackbar fits while the short-window chrome is capped', (
    tester,
  ) async {
    await pumpShell(tester, size: const Size(800, 260), textScale: 2);
    ScaffoldMessenger.of(
      tester.element(find.byType(HomePage)),
    ).showSnackBar(const SnackBar(content: Text('Saved')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    final errors = <Object>[];
    Object? error;
    while ((error = tester.takeException()) != null) {
      errors.add(error!);
    }
    await teardownTree(tester);
    expect(errors, isEmpty);
  });

  testWidgets('tiny window at text scale 2: no overflow; navigation still '
      'reachable', (tester) async {
    await pumpShell(tester, size: const Size(800, 260), textScale: 2);
    expect(tester.takeException(), isNull);
    expect(topOfFrameBottom(tester), greaterThanOrEqualTo(0));
    for (final part in [frameTab('Home'), find.byType(MiniPlayerSection)]) {
      expect(part.hitTestable(), findsOneWidget);
      expect(tester.getRect(part).bottom, lessThanOrEqualTo(260.5));
    }
    await teardownTree(tester);
  });

  testWidgets('tiny window, all banners + player: the top bar stays '
      'reachable', (tester) async {
    await pumpShell(tester, size: const Size(800, 260), textScale: 2);
    expect(tester.takeException(), isNull);
    expect(find.byTooltip('Settings').hitTestable(), findsOneWidget);
    final bar = tester.getRect(frameTopBar);
    expect(topOfFrameBottom(tester), greaterThanOrEqualTo(bar.bottom - 0.5));
    final region = tester.getSize(find.byType(ShellBannerRegion)).height;
    expect(region, lessThanOrEqualTo((260 - bar.height) * 0.3 + 0.5));
    await teardownTree(tester);
  });

  testWidgets('small window, page opened: its back button stays reachable', (
    tester,
  ) async {
    reduceMotion(tester);
    await pumpShell(tester, size: const Size(800, 260), textScale: 2);
    openAlbumDetail(
      tester.element(find.byType(HomePage)),
      const AlbumUI(id: 10, artistId: 1),
    );
    await tester.pumpAndSettle();
    _expectBackAboveTheBars(tester);
    await teardownTree(tester);
  });
}
