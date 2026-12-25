import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/album/album.dart';
import 'package:frontend/features/player/player.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/ui/artist_ui.dart';
import 'package:frontend/ui/artist_page.dart';
import 'package:frontend/ui/browse/browse_pages.dart';
import 'package:frontend/ui/feed/feed_header.dart';
import 'package:frontend/ui/home/home_page.dart';
import 'package:frontend/ui/navigation/library_routes.dart';
import 'package:frontend/ui/search_page.dart';
import 'package:frontend/ui/shell/detail_pages.dart';
import 'package:frontend/ui/widgets/filter_bar.dart';
import 'package:frontend/ui/widgets/full_player.dart';
import 'package:frontend/ui/widgets/track_card.dart';

import '../../helpers/frame_parts.dart';
import '../browse_harness.dart' show teardownTree;
import '../fake_home_suggestions_controls.dart';
import 'signed_in_stage.dart';

/// The artist that is downloaded, on top of whatever Home shows.
Future<void> openArtistOnHome(WidgetTester tester) async {
  openArtistDetail(
    tester.element(find.byType(HomePage)),
    const ArtistUI(id: 1, name: 'Downloaded Artist'),
  );
  await tester.pumpAndSettle();
}

/// A text field has focus (its node's context sits inside an EditableText).
bool textFocused() =>
    FocusManager.instance.primaryFocus?.context
        ?.findAncestorWidgetOfExactType<EditableText>() !=
    null;

late SignedInStage _stage;

/// The tabs of the signed-in frame, with the old pages in them.
void main() {
  _stage = SignedInStage();
  _barTests();
  _backTests();
  _menuTests();
  _barFrameTests();
  _searchFocusTests();
  _pressAgainTests();
  _toTopTests();
  _keptStateTests();
  _refreshTests();
  _escapeTests();
  _modalTests();
}

void _barTests() {
  testWidgets('Home is first; four tabs; one top bar with the actions', (
    tester,
  ) async {
    await _stage.show(tester);
    for (final name in ['Home', 'Library', 'Search', 'Queue']) {
      expect(frameTab(name), findsOneWidget, reason: name);
    }
    expect(find.byType(HomePage), findsOneWidget);
    expect(frameTopBar, findsOneWidget);
    expect(find.byType(AppBar), findsNothing);
    expect(find.byTooltip('Downloads'), findsOneWidget);
    expect(find.byTooltip('Settings'), findsOneWidget);
    expect(find.text('Artists'), findsOneWidget, reason: 'entry point');
    expect(
      _stage.browse.refreshes,
      0,
      reason: 'the session host syncs, not tabs',
    );
    await teardownTree(tester);
  });

  testWidgets('a browse page owns the only top bar; back returns to the root '
      'of its tab with the bar of the frame', (tester) async {
    await _stage.show(tester);
    await tester.tap(find.text('Albums'));
    await tester.pumpAndSettle();
    expect(find.byType(AlbumsBrowsePage), findsOneWidget);
    expect(find.byType(AppBar), findsOneWidget);
    expect(frameTopBar, findsNothing);
    expect(find.byType(BackButton), findsOneWidget);
    expect(frameTab('Home').hitTestable(), findsOneWidget, reason: 'stays');

    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.byType(AlbumsBrowsePage), findsNothing);
    expect(find.byType(ArtistsBrowsePage), findsOneWidget);
    expect(frameTopBar, findsOneWidget);
    expect(find.byType(AppBar), findsNothing);
    expect(find.byTooltip('Settings'), findsOneWidget);
    await teardownTree(tester);
  });
}

void _backTests() {
  testWidgets('system back pops the active tab\'s route, and at a root '
      'leaves the frame in place', (tester) async {
    await _stage.show(tester);
    await tester.tap(find.text('Albums'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Kept Album'));
    await tester.pumpAndSettle();
    expect(find.byType(AlbumPage), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(AlbumsBrowsePage), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(ArtistsBrowsePage), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(ArtistsBrowsePage), findsOneWidget);
    expect(frameTab('Library').hitTestable(), findsOneWidget);
    await teardownTree(tester);
  });

  // Back must never exit the app from a tab detail (stale nested-navigator
  // notifications) nor at the app root (existing policy).
  testWidgets('system back never exits the app: tab detail after a tab '
      'switch, and at the root', (tester) async {
    final platformCalls = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        platformCalls.add(call.method);
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await _stage.show(tester);
    await openArtistOnHome(tester);
    await tapFrameTab(tester, 'Search');
    await typeSearch(tester, 'Streaming');
    await tester.tap(find.text('Streaming Artist').first);
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute(); // Search detail -> Search root
    await tester.pumpAndSettle();
    await tapFrameTab(tester, 'Home');
    expect(find.byType(ArtistDetailPage), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(ArtistDetailPage), findsNothing);
    expect(find.byType(HomePage), findsOneWidget);
    await tester.binding.handlePopRoute(); // at the root
    await tester.pumpAndSettle();
    expect(find.byType(HomePage), findsOneWidget);
    expect(platformCalls, isNot(contains('SystemNavigator.pop')));
    await teardownTree(tester);
  });
}

void _menuTests() {
  // A menu sheet is no page above the root.
  testWidgets('a card menu sheet on the Search root keeps the top bar', (
    tester,
  ) async {
    await _stage.show(tester);
    await tapFrameTab(tester, 'Search');
    await typeSearch(tester, 'Streaming');
    await tester.longPress(find.text('Streaming Artist').first);
    await tester.pumpAndSettle();
    expect(find.text('Play Next'), findsOneWidget, reason: 'sheet open');
    expect(frameTopBar, findsOneWidget);
    expect(find.byTooltip('Settings'), findsOneWidget);
    await teardownTree(tester);
  });

  // A card menu opens above the whole frame, so its barrier covers the tab
  // bar — a sheet cannot be left open on a hidden tab — and closing it does
  // not put the focus back in the field underneath.
  testWidgets('a card menu sheet covers the tab bar; closing it does not '
      'focus the Search field', (tester) async {
    await _stage.show(tester);
    await tapFrameTab(tester, 'Search');
    await typeSearch(tester, 'Streaming');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();
    await tester.longPress(find.text('Streaming Artist').first);
    await tester.pumpAndSettle();
    expect(find.text('Play Next'), findsOneWidget);
    expect(frameTab('Home').hitTestable(), findsNothing);
    await tester.tapAt(const Offset(10, 10)); // the barrier
    await tester.pumpAndSettle();
    expect(find.text('Play Next'), findsNothing);
    expect(searchFocused(tester), isFalse);
    await teardownTree(tester);
  });
}

void _barFrameTests() {
  testWidgets('Home\'s search header shows the top bar in the same frame', (
    tester,
  ) async {
    await _stage.show(tester);
    await tapFrameTab(tester, 'Search');
    await typeSearch(tester, 'Streaming');
    await tester.tap(find.text('Streaming Artist').first);
    await tester.pumpAndSettle();
    await tapFrameTab(tester, 'Home');
    await tester.tap(
      find.descendant(
        of: find.byType(HomePage),
        matching: find.byType(FeedHeader),
      ),
    );
    await tester.pump(); // one frame
    expect(find.byType(SearchPage), findsOneWidget);
    expect(frameTopBar, findsOneWidget);
    expect(find.byType(AppBar), findsNothing, reason: 'the page left unseen');
    await tester.pumpAndSettle();
    await teardownTree(tester);
  });

  for (final size in [phoneWindow, desktopWindow]) {
    testWidgets('at ${size.width} px the top bar returns only after the pop '
        'transition, and neither Home nor the page jumps', (tester) async {
      await _stage.show(
        tester,
        size: size,
        safeArea: const EdgeInsets.only(top: 47),
      );
      final artist = find.byType(ArtistDetailPage);
      double topOf(Finder part) => tester.getRect(part).top;
      final header = find.byType(FeedHeader);
      final headerTop = topOf(header);

      openArtistDetail(
        tester.element(find.byType(HomePage)),
        const ArtistUI(id: 1, name: 'Downloaded Artist'),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(topOf(artist), 0);
      expect(topOf(header), headerTop);
      await tester.pumpAndSettle();

      await tester.tap(find.byType(BackButton));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(artist, findsOneWidget);
      expect(frameTopBar, findsNothing);
      expect(topOf(artist), 0);
      expect(topOf(header), headerTop);

      await tester.pumpAndSettle();
      expect(artist, findsNothing);
      expect(frameTopBar, findsOneWidget);
      expect(topOf(header), headerTop);
      await teardownTree(tester);
    });
  }

  testWidgets('a page that is closed or replaced without Back keeps the top '
      'bar right', (tester) async {
    await _stage.show(tester);
    final navigation = navigationOf(tester);
    await openArtistOnHome(tester);
    expect(frameTopBar, findsNothing);

    navigation
      ..popToRoot(ShellTab.home)
      ..open(const OpenArtist(ArtistScope(artistId: 2)));
    await tester.pumpAndSettle();
    expect(find.byType(ArtistDetailPage), findsOneWidget);
    expect(frameTopBar, findsNothing);

    navigation.popToRoot(ShellTab.home);
    await tester.pumpAndSettle();
    expect(find.byType(HomePage), findsOneWidget);
    expect(frameTopBar, findsOneWidget);
    await teardownTree(tester);
  });

  // No frame without a bar, none with two.
  testWidgets('switching tabs updates the top bar in the same frame', (
    tester,
  ) async {
    await _stage.show(tester);
    await openArtistOnHome(tester);
    expect(frameTopBar, findsNothing);

    await tester.tap(frameTab('Search'));
    await tester.pump(); // one frame
    expect(frameTopBar, findsOneWidget);
    expect(find.byType(AppBar), findsNothing);

    await tester.tap(frameTab('Home'));
    await tester.pump(); // one frame
    expect(frameTopBar, findsNothing);
    expect(find.widgetWithText(AppBar, 'Downloaded Artist'), findsOneWidget);
    await tester.pumpAndSettle();
    await teardownTree(tester);
  });
}

void _searchFocusTests() {
  testWidgets('selecting Search focuses its field; leaving unfocuses it', (
    tester,
  ) async {
    await _stage.show(tester);
    expect(searchFocused(tester), isFalse, reason: 'no offstage autofocus');
    await tapFrameTab(tester, 'Search');
    expect(searchFocused(tester), isTrue);
    // Not by a tap, which could take the focus itself.
    navigationOf(tester).selectTab(ShellTab.home);
    await tester.pumpAndSettle();
    expect(find.byType(HomePage), findsOneWidget);
    expect(searchFocused(tester), isFalse);
    expect(tester.testTextInput.isVisible, isFalse);
    await teardownTree(tester);
  });

  testWidgets('Home\'s search affordance selects Search, pops its routes '
      'and focuses the field', (tester) async {
    await _stage.show(tester);
    await tapFrameTab(tester, 'Search');
    await typeSearch(tester, 'Song');
    await tester.tap(find.text('Kept Song').first);
    await tester.pumpAndSettle();
    // Open an artist from Search to leave a detail on its stack.
    await typeSearch(tester, 'Streaming');
    await tester.tap(find.text('Streaming Artist').first);
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, 'Streaming Artist'), findsOneWidget);
    await tapFrameTab(tester, 'Home');

    await tester.tap(
      find.descendant(
        of: find.byType(HomePage),
        matching: find.byType(FeedHeader),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, 'Streaming Artist'), findsNothing);
    expect(find.byType(SearchPage), findsOneWidget);
    expect(searchFocused(tester), isTrue);
    expect(
      searchField(tester).controller!.text,
      'Streaming',
      reason: 'query retained',
    );
    await teardownTree(tester);
  });

  testWidgets('returning to Search on a retained detail keeps it and does '
      'not steal focus', (tester) async {
    await _stage.show(tester);
    await tapFrameTab(tester, 'Search');
    await typeSearch(tester, 'Streaming');
    await tester.tap(find.text('Streaming Artist').first);
    await tester.pumpAndSettle();
    await tapFrameTab(tester, 'Home');
    await tapFrameTab(tester, 'Search');
    expect(find.widgetWithText(AppBar, 'Streaming Artist'), findsOneWidget);
    expect(searchFocused(tester), isFalse);
    await teardownTree(tester);
  });
}

void _pressAgainTests() {
  testWidgets('re-tap with a detail on top pops to the root only, keeping '
      'query and chip', (tester) async {
    await _stage.show(tester);
    await tapFrameTab(tester, 'Search');
    await typeSearch(tester, 'Song');
    await tester.tap(find.byKey(FilterBar.downloadedChipKey));
    await tester.pumpAndSettle();
    await typeSearch(tester, 'Downloaded');
    await tester.tap(find.text('Downloaded Artist').first);
    await tester.pumpAndSettle();
    await tapFrameTab(tester, 'Search');
    expect(find.widgetWithText(AppBar, 'Downloaded Artist'), findsNothing);
    expect(searchField(tester).controller!.text, 'Downloaded');
    expect(
      tester
          .widget<FilterChip>(find.byKey(FilterBar.downloadedChipKey))
          .selected,
      isTrue,
    );
    await teardownTree(tester);
  });

  // Two routes deep, so pop-once can't pass for pop-to-root (re-tap and
  // Home's search header).
  for (final viaHeader in [false, true]) {
    testWidgets('${viaHeader ? 'Home\'s search header' : 're-tap'} pops a '
        'two-route Search stack to its root, keeping query and chip', (
      tester,
    ) async {
      await _stage.show(tester);
      await tapFrameTab(tester, 'Search');
      await typeSearch(tester, 'Streaming');
      await tester.tap(find.byKey(FilterBar.downloadedChipKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(FilterBar.downloadedChipKey)); // OFF again
      await tester.pumpAndSettle();
      await tester.tap(find.text('Streaming Artist').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remote Album'));
      await tester.pumpAndSettle();
      expect(find.byType(AlbumPage), findsOneWidget);
      if (viaHeader) {
        await tapFrameTab(tester, 'Home');
        await tester.tap(
          find.descendant(
            of: find.byType(HomePage),
            matching: find.byType(FeedHeader),
          ),
        );
        await tester.pumpAndSettle();
      } else {
        await tapFrameTab(tester, 'Search');
      }
      expect(find.byType(AlbumPage), findsNothing);
      expect(find.widgetWithText(AppBar, 'Streaming Artist'), findsNothing);
      expect(find.byType(SearchPage), findsOneWidget);
      expect(frameTopBar, findsOneWidget);
      expect(searchField(tester).controller!.text, 'Streaming');
      expect(
        tester
            .widget<FilterChip>(find.byKey(FilterBar.downloadedChipKey))
            .selected,
        isFalse,
      );
      await teardownTree(tester);
    });
  }
}

void _toTopTests() {
  testWidgets('re-tap on a visible root scrolls it to the top', (tester) async {
    await _stage.addZedSongs();
    // Low enough for Search to scroll.
    await _stage.show(tester, size: const Size(390, 600));
    await tapFrameTab(tester, 'Search');
    await typeSearch(tester, 'Zed');
    final feed = find.descendant(
      of: find.byType(SearchPage),
      matching: find.byType(CustomScrollView),
    );
    await tester.drag(feed, const Offset(0, -300));
    await tester.pumpAndSettle();
    ScrollPosition pos() => tester
        .state<ScrollableState>(
          find.descendant(of: feed, matching: find.byType(Scrollable)).first,
        )
        .position;
    expect(pos().pixels, greaterThan(0));
    await tapFrameTab(tester, 'Search');
    expect(pos().pixels, 0);
    expect(searchField(tester).controller!.text, 'Zed');
    await teardownTree(tester);
  });

  testWidgets('re-tap on the Library root scrolls the artists to the top', (
    tester,
  ) async {
    await _stage.addZedSongs();
    await _stage.show(tester, size: const Size(390, 600));
    await tapFrameTab(tester, 'Library');
    final grid = find.descendant(
      of: find.byType(ArtistsPage),
      matching: find.byType(GridView),
    );
    await tester.drag(grid, const Offset(0, -300));
    await tester.pumpAndSettle();
    final pos = tester
        .state<ScrollableState>(
          find.descendant(of: grid, matching: find.byType(Scrollable)),
        )
        .position;
    expect(pos.pixels, greaterThan(0));
    await tapFrameTab(tester, 'Library');
    expect(pos.pixels, 0);
    await teardownTree(tester);
  });

  testWidgets('re-tap on the visible Home root scrolls it to the top', (
    tester,
  ) async {
    // One rail track gives Home enough height to scroll.
    _stage.suggestions = FakeHomeSuggestionsControls(
      tracks: [await _stage.song(tester, 'd1')],
    );
    await _stage.show(tester, size: const Size(390, 330));
    final feed = find
        .descendant(
          of: find.byType(HomePage),
          matching: find.byType(Scrollable),
        )
        .first;
    await tester.drag(feed, const Offset(0, -200));
    await tester.pumpAndSettle();
    final pos = tester.state<ScrollableState>(feed).position;
    expect(pos.pixels, greaterThan(0), reason: 'precondition: scrolled');
    await tapFrameTab(tester, 'Home');
    expect(pos.pixels, 0);
    await teardownTree(tester);
  });
}

void _keptStateTests() {
  // A hidden Search with a live query catches up on an outage (Riverpod
  // replays the last missed offline change on resume).
  testWidgets('hidden Search with a query re-runs downloaded-only after an '
      'outage while Home was visible', (tester) async {
    await _stage.show(tester);
    await tapFrameTab(tester, 'Search');
    await typeSearch(tester, 'Song');
    expect(find.byType(TrackCard), findsNWidgets(2));
    await tapFrameTab(tester, 'Home');
    _stage.harness.offline.set(true);
    await tester.pumpAndSettle();
    await tapFrameTab(tester, 'Search');
    expect(
      tester
          .widget<FilterChip>(find.byKey(FilterBar.downloadedChipKey))
          .selected,
      isTrue,
    );
    expect(find.byType(TrackCard), findsOneWidget);
    expect(find.text('Kept Song'), findsOneWidget);
    await teardownTree(tester);
  });

  testWidgets('switching tabs keeps each tab\'s route, query and chip', (
    tester,
  ) async {
    await _stage.show(tester);
    await tester.tap(find.text('Tracks'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(FilterBar.downloadedChipKey));
    await tester.pumpAndSettle();
    expect(find.text('Remote Song'), findsNothing);

    await tapFrameTab(tester, 'Search');
    expect(
      tester
          .widget<FilterChip>(find.byKey(FilterBar.downloadedChipKey))
          .selected,
      isFalse,
      reason: 'Search has its own chip',
    );
    await typeSearch(tester, 'Song');
    expect(find.byType(TrackCard), findsNWidgets(2));

    await tapFrameTab(tester, 'Library');
    expect(find.byType(TracksBrowsePage), findsOneWidget);
    expect(
      tester
          .widget<FilterChip>(find.byKey(FilterBar.downloadedChipKey))
          .selected,
      isTrue,
    );
    await tapFrameTab(tester, 'Search');
    expect(searchField(tester).controller!.text, 'Song');
    await teardownTree(tester);
  });
}

void _refreshTests() {
  testWidgets('tab taps never sync; opening Tracks browse does once', (
    tester,
  ) async {
    await _stage.show(tester);
    for (final name in ['Search', 'Library', 'Home']) {
      await tapFrameTab(tester, name);
      await tapFrameTab(tester, name);
    }
    expect(_stage.browse.refreshes, 0);
    await tester.tap(find.text('Tracks'));
    await tester.pumpAndSettle();
    expect(_stage.browse.refreshes, 1);
    await teardownTree(tester);
  });

  testWidgets('fresh Home -> Search finds the mirror without any browse '
      'visit', (tester) async {
    await _stage.show(tester);
    await tapFrameTab(tester, 'Search');
    await typeSearch(tester, 'Song');
    expect(find.byType(TrackCard), findsNWidgets(2));
    expect(_stage.browse.refreshes, 0);
    await teardownTree(tester);
  });
}

void _escapeTests() {
  testWidgets('Escape in a focused browse search field unfocuses it, then '
      'pops', (tester) async {
    await _stage.show(tester);
    await tester.tap(find.text('Albums'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextField, 'Search albums'));
    await tester.pump();
    expect(textFocused(), isTrue, reason: 'precondition: field focused');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(AlbumsBrowsePage), findsOneWidget);
    expect(textFocused(), isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(AlbumsBrowsePage), findsNothing);
    await teardownTree(tester);
  });

  // Tab back asks the route (maybePop), so a route's PopScope guard is
  // honoured.
  testWidgets('system back respects a tab route that refuses to pop', (
    tester,
  ) async {
    await _stage.show(tester);
    final nav = Navigator.of(tester.element(find.byType(HomePage)));
    unawaited(
      nav.push(
        MaterialPageRoute<void>(
          builder: (_) => const PopScope(
            canPop: false,
            child: Scaffold(body: Text('guarded')),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('guarded'), findsOneWidget);
    await teardownTree(tester);
  });
}

void _modalTests() {
  // An open modal closes first, by system back and by Escape, and the route
  // under it stays.
  for (final input in ['system back', 'Escape']) {
    Future<void> goBack(WidgetTester tester) async {
      if (input == 'Escape') {
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      } else {
        await tester.binding.handlePopRoute();
      }
      await tester.pumpAndSettle();
    }

    testWidgets('$input closes the full player over a tab detail, then the '
        'detail', (tester) async {
      await _stage.show(tester);
      await tester.tap(find.text('Albums'));
      await tester.pumpAndSettle();
      await _stage.play(tester);
      await tester.tap(find.byType(MiniPlayerSection));
      await tester.pumpAndSettle();
      expect(find.byType(FullPlayer), findsOneWidget);

      await goBack(tester);
      expect(find.byType(FullPlayer), findsNothing);
      expect(find.byType(AlbumsBrowsePage), findsOneWidget);
      await goBack(tester);
      expect(find.byType(AlbumsBrowsePage), findsNothing);
      await teardownTree(tester);
    });

    testWidgets('$input closes a card menu sheet on the Search root only', (
      tester,
    ) async {
      await _stage.show(tester);
      await tapFrameTab(tester, 'Search');
      await typeSearch(tester, 'Streaming');
      await tester.longPress(find.text('Streaming Artist').first);
      await tester.pumpAndSettle();
      expect(find.text('Play Next'), findsOneWidget);
      await goBack(tester);
      expect(find.text('Play Next'), findsNothing);
      expect(find.byType(SearchPage), findsOneWidget);
      expect(frameTopBar, findsOneWidget);
      expect(searchField(tester).controller!.text, 'Streaming');
      expect(find.text('Streaming Artist'), findsWidgets);
      await teardownTree(tester);
    });
  }

  testWidgets('Escape pops a browse route like system back', (tester) async {
    await _stage.show(tester);
    await tester.tap(find.text('Albums'));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(AlbumsBrowsePage), findsNothing);
    expect(find.byType(ArtistsBrowsePage), findsOneWidget);
    await teardownTree(tester);
  });
}

// skipOffstage: false — Search's root stays mounted (offstage) on Home.
TextField searchField(WidgetTester tester) => tester.widget<TextField>(
  find.descendant(
    of: find.byType(SearchPage, skipOffstage: false),
    matching: find.byType(TextField, skipOffstage: false),
    skipOffstage: false,
  ),
);

bool searchFocused(WidgetTester tester) =>
    searchField(tester).focusNode!.hasFocus;
