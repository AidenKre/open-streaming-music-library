import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/player/player.dart';
import 'package:frontend/models/ui/artist_ui.dart';
import 'package:frontend/services/session_service.dart'
    show ServerBlockedReason;
import 'package:frontend/ui/home/home_page.dart';
import 'package:frontend/ui/navigation/library_routes.dart';
import 'package:frontend/ui/shell/detail_pages.dart';
import 'package:frontend/ui/shell/frame_banner_column.dart';
import 'package:frontend/ui/shell/shell_chrome.dart';
import 'package:frontend/ui/widgets/offline_banner.dart';
import 'package:frontend/ui/widgets/server_blocked_banner.dart';

import '../../helpers/frame_parts.dart';
import '../../helpers/pump_app.dart';
import 'app_frame_stage.dart' show setWindow;
import 'signed_in_stage.dart';

late SignedInStage _stage;

/// Where the pages stand between the bars of the frame, and what an old page
/// is told of what covers it.
void main() {
  _stage = SignedInStage();
  _pagePlaceTests();
  _coveredTests();
  _bannerTests();
}

final _home = find.byType(HomePage, skipOffstage: false);

EdgeInsets _homeInsets(WidgetTester tester) =>
    ShellChromeInsets.of(tester.element(_home));

void _pagePlaceTests() {
  testWidgets('Home stands between the top bar and the bottom bars, and is '
      'told that nothing covers it', (tester) async {
    await _stage.show(tester);
    expect(tester.getRect(_home).top, tester.getRect(frameTopBar).bottom);
    expect(tester.getRect(_home).bottom, topOfFrameBottom(tester));
    expect(topOfFrameBottom(tester), phoneWindow.height - 56 - 56);
    expect(ShellChromeInsets.maybeOf(tester.element(_home)), isNotNull);
    expect(_homeInsets(tester), EdgeInsets.zero);
    await teardownTree(tester);
  });

  testWidgets('the mini player takes its height from the page, as much with a '
      'track as with nothing playing', (tester) async {
    await _stage.show(tester);
    final player = find.byType(MiniPlayerSection);
    final idle = tester.getRect(player);
    expect(idle.height, 56);
    expect(tester.getRect(_home).bottom, idle.top);

    await _stage.play(tester);
    expect(tester.getRect(player), idle);
    expect(tester.getRect(_home).bottom, idle.top);
    expect(_homeInsets(tester), EdgeInsets.zero);
    await teardownTree(tester);
  });

  testWidgets('a page with a bar of its own begins at the top of the window, '
      'and the root has its place again when it leaves', (tester) async {
    await _stage.show(tester);
    final place = tester.getRect(_home);
    openArtistDetail(
      tester.element(_home),
      const ArtistUI(id: 1, name: 'Downloaded Artist'),
    );
    await tester.pumpAndSettle();
    expect(frameTopBar, findsNothing);
    expect(tester.getRect(find.byType(ArtistDetailPage)).top, 0);
    expect(_homeInsets(tester), EdgeInsets.zero);

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(frameTopBar, findsOneWidget);
    expect(tester.getRect(_home), place);
    await teardownTree(tester);
  });

  testWidgets('a soft keyboard hides the bottom bars, and the page ends at '
      'the keyboard', (tester) async {
    await _stage.show(tester);
    final place = tester.getRect(_home);
    setWindow(tester, phoneWindow, keyboard: 336);
    await tester.pumpAndSettle();
    expect(frameTab('Home'), findsNothing);
    expect(tester.getRect(_home).bottom, phoneWindow.height - 336);
    expect(_homeInsets(tester).bottom, 0);

    setWindow(tester, phoneWindow);
    await tester.pumpAndSettle();
    expect(frameTab('Home'), findsOneWidget);
    expect(tester.getRect(_home), place);
    await teardownTree(tester);
  });
}

void _coveredTests() {
  testWidgets('on a wide window a banner lies over Home, which is told how '
      'much of its end that covers', (tester) async {
    await _stage.show(tester, size: desktopWindow);
    expect(tester.getRect(_home).bottom, topOfFrameBottom(tester));
    expect(_homeInsets(tester), EdgeInsets.zero);

    _stage.harness.offline.set(true);
    await tester.pumpAndSettle();
    final banner = tester.getSize(find.byType(OfflineBanner)).height;
    expect(banner, greaterThan(0));
    expect(
      topOfFrameBottom(tester),
      closeTo(tester.getRect(_home).bottom - banner, 0.1),
    );
    expect(_homeInsets(tester).bottom, closeTo(banner, 0.1));
    expect(_homeInsets(tester).top, 0);
    await teardownTree(tester);
  });
}

void _bannerTests() {
  // Blocked behaves as offline, but says why and offers the way out instead
  // of the generic offline banner.
  testWidgets('a blocked session shows its banner instead of the offline one', (
    tester,
  ) async {
    _stage.session.serverBlocked = ServerBlockedReason.differentServer;
    await _stage.show(tester);
    _stage.harness.offline.set(true);
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(FrameBannerColumn),
        matching: find.byType(ServerBlockedBanner),
      ),
      findsOneWidget,
    );
    expect(find.textContaining('Different server'), findsOneWidget);
    expect(find.byType(OfflineBanner), findsNothing);

    _stage.session.setBlocked(ServerBlockedReason.none);
    await tester.pumpAndSettle();
    expect(find.textContaining('Different server'), findsNothing);
    expect(find.byType(OfflineBanner), findsOneWidget);
    await teardownTree(tester);
  });

  // Signed out behaves as offline too, with its own banner.
  testWidgets('a signed-out session shows its banner instead of the offline '
      'one', (tester) async {
    _stage.session.serverBlocked = ServerBlockedReason.signedOut;
    await _stage.show(tester);
    _stage.harness.offline.set(true);
    await tester.pumpAndSettle();
    expect(find.textContaining('Signed out'), findsOneWidget);
    expect(find.byType(OfflineBanner), findsNothing);
    await teardownTree(tester);
  });
}
