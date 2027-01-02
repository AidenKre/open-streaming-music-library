import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/album/album.dart';
import 'package:frontend/features/artist/artist.dart';
import 'package:frontend/features/downloads/downloads.dart';
import 'package:frontend/features/duplicates/duplicates.dart';
import 'package:frontend/features/get_info/get_info.dart';
import 'package:frontend/features/player/player.dart';
import 'package:frontend/features/recently_added/recently_added.dart';
import 'package:frontend/features/recently_played/recently_played.dart';
import 'package:frontend/features/settings/settings.dart' show SyncStoragePage;
import 'package:frontend/features/stats/stats.dart';
import 'package:frontend/features/uploads/uploads.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/ui/browse/browse_pages.dart';
import 'package:frontend/ui/home/home_page.dart';
import 'package:frontend/ui/search_page.dart';
import 'package:frontend/ui/shell/blocked_server_page.dart';
import 'package:frontend/ui/shell/destination_answer.dart';
import 'package:frontend/ui/shell/destination_switch.dart';
import 'package:frontend/ui/shell/frame_top_bar.dart';
import 'package:frontend/ui/widgets/filter_bar.dart';

import '../../helpers/frame_parts.dart';
import '../../helpers/pump_app.dart';
import 'destination_switch_harness.dart' show destinationRows;
import 'signed_in_stage.dart';

late SignedInStage _stage;

/// How pages stand in the frame: the old ones with one top bar, kept over a
/// change of the tab, and with their messages above its bottom; a new one with
/// the top bar of a wide frame.
void main() {
  _stage = SignedInStage();
  _oneTopBarTests();
  _newPageTests();
  _keptPlaceTests();
  _keyboardTests();
  _messageTests();
}

void _oneTopBarTests() {
  for (final size in [phoneWindow, desktopWindow]) {
    testWidgets('at ${size.width} px exactly one top bar is on screen: that of '
        'the frame on a root, and its own on every old page', (tester) async {
      await _stage.show(tester, size: size);
      final own = find.byType(AppBar);
      for (final tab in [ShellTab.home, ShellTab.library, ShellTab.search]) {
        navigationOf(tester).selectTab(tab);
        await tester.pumpAndSettle();
        expect(frameTopBar, findsOneWidget, reason: tab.label);
        expect(own, findsNothing, reason: tab.label);
      }

      navigationOf(tester).selectTab(ShellTab.home);
      for (final (:destination, :page, :above, tab: _, takesPlace: _)
          in destinationRows) {
        // The new pages have no AppBar.
        const newPages = [
          AlbumPage,
          ArtistPage,
          BlockedServerPage,
          DownloadsPage,
          DuplicatesPage,
          GetInfoCollectionPage,
          GetInfoPage,
          PlayerPage,
          RankingPage,
          RecentlyAddedPage,
          RecentlyPlayedPage,
          StatsPage,
          SyncStoragePage,
          UploadChildrenPage,
          UploadsPage,
        ];
        if (page == null || newPages.contains(page)) continue;
        final reason = '${destination.runtimeType} with $page';
        effectsOf(tester).open(destination);
        await drawMotion(tester);
        expect(find.byType(page), findsOneWidget, reason: reason);
        expect(own, findsOneWidget, reason: reason);
        expect(tester.getRect(own).top, 0, reason: reason);
        expect(frameTopBar, findsNothing, reason: reason);

        if (above) Navigator.of(tester.element(find.byType(page))).pop();
        navigationOf(tester)
          ..popToRoot(navigationStateOf(tester).tab)
          ..selectTab(ShellTab.home);
        await drawMotion(tester);
        expect(frameTopBar, findsOneWidget, reason: 'after $reason');
      }
      await teardownTree(tester);
    });
  }
}

void _newPageTests() {
  for (final (size, bars, pageTop) in [
    (phoneWindow, findsNothing, 0.0),
    (desktopWindow, findsOneWidget, WideTopBar.height),
  ]) {
    testWidgets('at ${size.width} px a page with a first line but no AppBar of '
        'its own has the top bar of the frame only in a wide window, and after '
        'Back the root has it again', (tester) async {
      const page = Placeholder();
      await _stage.show(
        tester,
        size: size,
        overrides: [
          destinationSwitchProvider.overrideWithValue(
            (destination) => destination is OpenStats
                ? const OpensPage(page)
                : answerTo(destination),
          ),
        ],
      );
      expect(frameTopBar, findsOneWidget);

      effectsOf(tester).open(const OpenStats());
      await tester.pumpAndSettle();
      expect(tester.getRect(find.byWidget(page)).top, pageTop);
      expect(frameTopBar, bars);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byWidget(page), findsNothing);
      expect(find.byType(HomePage), findsOneWidget);
      expect(frameTopBar, findsOneWidget);
      await teardownTree(tester);
    });
  }
}

/// What scrolls [page] up and down.
Finder _scrollableOf(Type page) => find
    .descendant(
      of: find.descendant(
        of: find.byType(page),
        matching: find.byType(CustomScrollView),
      ),
      matching: find.byType(Scrollable),
    )
    .first;

double _offsetOf(WidgetTester tester, Type page) =>
    tester.state<ScrollableState>(_scrollableOf(page)).position.pixels;

bool _isDownloadedOnly(WidgetTester tester) =>
    tester.widget<FilterChip>(find.byKey(FilterBar.downloadedChipKey)).selected;

void _keptPlaceTests() {
  testWidgets('after a change of the tab and back, Home and Search have their '
      'chip, their text and their scroll place, and an album that an old page '
      'opened is still open', (tester) async {
    // Low enough for both to scroll.
    await _stage.show(tester, size: const Size(390, 536));
    final chip = find.byKey(FilterBar.downloadedChipKey);
    await tester.scrollUntilVisible(
      chip,
      100,
      scrollable: _scrollableOf(HomePage),
    );
    await tester.pumpAndSettle();
    await tester.tap(chip);
    await tester.pumpAndSettle();
    final homePlace = _offsetOf(tester, HomePage);
    expect(homePlace, greaterThan(0));
    expect(_isDownloadedOnly(tester), isTrue);

    await tapFrameTab(tester, 'Search');
    expect(_isDownloadedOnly(tester), isFalse);
    await typeSearch(tester, 'Kept');
    await tester.drag(_scrollableOf(SearchPage), const Offset(0, -60));
    await tester.pumpAndSettle();
    final searchPlace = _offsetOf(tester, SearchPage);
    expect(searchPlace, greaterThan(0));
    expect(searchPlace, isNot(homePlace));

    await tapFrameTab(tester, 'Library');
    await tester.tap(find.text('Streaming Artist'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remote Album'));
    await tester.pumpAndSettle();

    await tapFrameTab(tester, 'Home');
    expect(_offsetOf(tester, HomePage), homePlace);
    expect(_isDownloadedOnly(tester), isTrue);

    await tapFrameTab(tester, 'Search');
    expect(_offsetOf(tester, SearchPage), searchPlace);
    expect(_isDownloadedOnly(tester), isFalse);
    expect(find.widgetWithText(TextField, 'Kept'), findsOneWidget);

    await tapFrameTab(tester, 'Library');
    expect(find.byType(AlbumPage), findsOneWidget);
    expect(navigationStateOf(tester).pages, const [
      OpenArtist(ArtistScope(artistId: 2)),
      OpenAlbum(AlbumScope(artistId: 2, albumId: 20)),
    ]);
    await teardownTree(tester);
  });
}

void _keyboardTests() {
  testWidgets('Search scrolled to its end above the keyboard has its place '
      'after a visit to Home, where the keyboard is away', (tester) async {
    void raiseKeyboard(double height) =>
        tester.view.viewInsets = FakeViewPadding(bottom: height);
    addTearDown(tester.view.resetViewInsets);
    await _stage.addZedSongs();
    await _stage.show(tester);
    await tapFrameTab(tester, 'Search');
    raiseKeyboard(300);
    await typeSearch(tester, 'Zed');
    final position = tester
        .state<ScrollableState>(_scrollableOf(SearchPage))
        .position;
    position.jumpTo(position.maxScrollExtent);
    await tester.pumpAndSettle();
    final place = position.pixels;
    expect(place, greaterThan(0));

    navigationOf(tester).selectTab(ShellTab.home);
    raiseKeyboard(0);
    await tester.pumpAndSettle();
    raiseKeyboard(300);
    navigationOf(tester).selectTab(ShellTab.search);
    await tester.pumpAndSettle();
    expect(_offsetOf(tester, SearchPage), place);
    await teardownTree(tester);
  });
}

void _messageTests() {
  for (final size in [phoneWindow, desktopWindow]) {
    testWidgets('at ${size.width} px a message of an old page stands above the '
        'banners, the player and the bars, on a root and on a page', (
      tester,
    ) async {
      await _stage.show(tester, size: size);
      await _stage.play(tester);
      _stage.harness.offline.set(true);
      await tester.pumpAndSettle();
      for (final (page, words) in [
        (HomePage, 'a message of Home'),
        (TracksBrowsePage, 'a message of the tracks'),
      ]) {
        if (page == TracksBrowsePage) {
          effectsOf(tester).open(oldPageOnTab);
          await tester.pumpAndSettle();
        }
        final messenger = ScaffoldMessenger.of(
          tester.element(find.byType(page)),
        )..showSnackBar(SnackBar(content: Text(words)));
        await tester.pumpAndSettle();
        expect(find.text(words).hitTestable(), findsOneWidget);
        expect(
          tester.getRect(find.text(words)).bottom,
          lessThanOrEqualTo(topOfFrameBottom(tester)),
        );
        messenger.removeCurrentSnackBar();
        await tester.pumpAndSettle();
      }
      await teardownTree(tester);
    });
  }
}
