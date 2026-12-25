import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/features/album/album.dart';
import 'package:frontend/features/artist/artist.dart';
import 'package:frontend/features/get_info/get_info.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/repositories/browse_repository.dart';
import 'package:frontend/ui/albums_page.dart';
import 'package:frontend/ui/artist_page.dart' show ArtistsPage;
import 'package:frontend/ui/browse/browse_pages.dart';
import 'package:frontend/ui/common/track_row.dart';
import 'package:frontend/ui/downloaded_tracks_page.dart';
import 'package:frontend/ui/mixins/cursor_pagination_mixin.dart';
import 'package:frontend/ui/navigation/ask_for_destination.dart';
import 'package:frontend/ui/session_controller.dart';
import 'package:frontend/ui/tracks_page.dart';
import 'package:frontend/ui/widgets/library_card.dart';
import 'package:frontend/ui/widgets/track_tile.dart';

import '../../helpers/frame_parts.dart';
import '../../helpers/library_seed.dart' show SeedTrack, seedLibrary;
import '../../helpers/signed_in_app.dart';
import '../../helpers/test_database.dart';
import '../browse_harness.dart';
import '../fake_session_controls.dart';

late AppDatabase _db;
late BrowseHarness _h;

/// Every surface in the frame pads its end by what covers it there, so its last
/// item is reachable above the bars and the banners.
void main() {
  setUp(() async {
    _db = testDatabase(closeAtEnd: false);
    await seedLibrary(_db, _tracks);
    _h = await BrowseHarness.create(_db);
  });

  tearDown(() async {
    await _db.close();
    await _h.dispose();
  });

  _browseTests();
  _detailTests();
  _infoTests();
}

final _tracks = [
  // Artist 1: 20 single-track albums (the full list of an artist's page).
  for (var i = 1; i <= 20; i++)
    SeedTrack(
      uuid: 'a$i',
      title: 'Song A$i',
      artistId: 1,
      artist: 'Ann',
      albumId: i,
      album: 'Album $i',
      downloaded: i <= 12,
    ),
  // Artist 2: one album with 30 tracks (album detail list).
  for (var i = 1; i <= 30; i++)
    SeedTrack(
      uuid: 'b$i',
      title: 'Song B$i',
      artistId: 2,
      artist: 'Bo',
      albumId: 100,
      album: 'Big',
      trackNumber: i,
      downloaded: i <= 10,
    ),
  // 40 more artists (Artists browse > one window).
  for (var i = 1; i <= 40; i++)
    SeedTrack(
      uuid: 'c$i',
      title: 'Song C$i',
      artistId: 10 + i,
      artist: 'Artist $i',
      albumId: 200 + i,
      album: 'Cee $i',
    ),
];

Future<void> _pumpShell(WidgetTester tester) async {
  await tester.pumpWidget(
    _h.wrap(
      signedInApp(),
      overrides: [
        sessionControlsProvider.overrideWithValue(FakeSessionControls()),
      ],
    ),
  );
  await tester.pumpAndSettle();
}

/// Page to the true end (growing windows), then check the last item. Each
/// jump to the end is followed by a settle and a fresh read of the extent:
/// the scroll goes on while the extent grows, and ends only after a jump at
/// the settled extent with nothing pending. [pager] is the paged page whose
/// mounted state says whether its window still has more, is loading or has
/// failed; without it (search results, a list shorter than a page) the
/// settled extent alone says the end was reached.
Future<void> _expectLastAboveChrome(
  WidgetTester tester,
  Finder within,
  Finder items, {
  Finder? pager,
}) async {
  final scrollable = find
      .descendant(of: within, matching: find.byType(Scrollable))
      .last;
  bool pending() {
    if (pager == null) return false;
    final page = tester.state(pager) as CursorPaginationMixin<Object?>;
    return page.hasMore || page.isLoading || page.paginationFailed;
  }

  var atEnd = false;
  for (var jumps = 0; jumps < 8 && !atEnd; jumps++) {
    final pos = tester.state<ScrollableState>(scrollable).position;
    final extent = pos.maxScrollExtent;
    pos.jumpTo(extent);
    await tester.pumpAndSettle();
    final settled = tester.state<ScrollableState>(scrollable).position;
    atEnd = settled.maxScrollExtent == extent && !pending();
  }
  expect(atEnd, isTrue, reason: 'the list never reached its terminal rows');
  final last = tester.getRect(
    find.descendant(of: within, matching: items).last,
  );
  final chromeTop = topOfFrameBottom(tester);
  expect(
    last.bottom,
    lessThanOrEqualTo(chromeTop + 0.5),
    reason: 'last item ${last.bottom} vs chrome top $chromeTop',
  );
}

Future<void> _openEntry(WidgetTester tester, String label) async {
  // The entry card ('Downloaded' is also the Home chip's label).
  await tester.tap(find.byKey(ValueKey('entry.${label.toLowerCase()}')));
  await tester.pumpAndSettle();
}

void _browseTests() {
  testWidgets('Artists browse grid', (tester) async {
    await _pumpShell(tester);
    await _openEntry(tester, 'Artists');
    await _expectLastAboveChrome(
      tester,
      find.byType(ArtistsBrowsePage),
      find.byType(LibraryCard),
      pager: find.byType(ArtistsPage),
    );
    await teardownTree(tester);
  });

  testWidgets('Albums browse grid', (tester) async {
    await _pumpShell(tester);
    await _openEntry(tester, 'Albums');
    await _expectLastAboveChrome(
      tester,
      find.byType(AlbumsBrowsePage),
      find.byType(LibraryCard),
      pager: find.byType(AlbumsPage),
    );
    await teardownTree(tester);
  });

  testWidgets('Tracks browse list and its search results', (tester) async {
    await _pumpShell(tester);
    await _openEntry(tester, 'Tracks');
    await _expectLastAboveChrome(
      tester,
      find.byType(TracksBrowsePage),
      find.byType(TrackTile),
      pager: find.byType(TracksPage),
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Search tracks'),
      'Song',
    );
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    await _expectLastAboveChrome(
      tester,
      find.byType(TracksBrowsePage),
      find.byType(TrackTile),
    );
    await teardownTree(tester);
  });

  testWidgets('Downloaded list', (tester) async {
    await _pumpShell(tester);
    await _openEntry(tester, 'Downloaded');
    await _expectLastAboveChrome(
      tester,
      find.byType(DownloadedTracksPage),
      find.byType(TrackTile),
    );
    await teardownTree(tester);
  });
}

void _detailTests() {
  testWidgets('the albums of an artist and the tracks of an album', (
    tester,
  ) async {
    await _pumpShell(tester);
    await _openEntry(tester, 'Artists');
    await tester.tap(find.text('Ann'));
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('See all 20 albums'));
    await tester.pumpAndSettle();
    await _expectLastAboveChrome(
      tester,
      find.byType(ArtistPage),
      find.textContaining('Album '),
    );
    await tester.binding.handlePopRoute(); // back to the overview
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    // 'Bo' sorts after 'Artist 1..40': reach it through the in-page search.
    await tester.enterText(
      find.widgetWithText(TextField, 'Search artists'),
      'Bo',
    );
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(of: find.byType(LibraryCard), matching: find.text('Bo')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Big').first);
    await tester.pumpAndSettle();
    final album = find.byType(AlbumPage);
    // The list of the page, and no other, is what is scrolled.
    expect(
      find.descendant(of: album, matching: find.byType(Scrollable)),
      findsOneWidget,
    );
    await _expectLastAboveChrome(tester, album, find.byType(TrackRow));
    expect(
      tester
          .widget<TrackRow>(
            find.descendant(of: album, matching: find.byType(TrackRow)).last,
          )
          .title,
      'Song B30',
    );
    await teardownTree(tester);
  });
}

void _infoTests() {
  testWidgets('Get info: the last row is reachable', (tester) async {
    await _pumpShell(tester);
    final track = await tester.runAsync(
      () => BrowseRepository(_db).getTrack('b1'),
    );
    askForDestination(
      tester.element(find.text('Artists')),
      OpenGetInfo(TrackScope(track!)),
    );
    await tester.pumpAndSettle();
    final page = find.byType(GetInfoPage);
    final scrollable = find
        .descendant(of: page, matching: find.byType(Scrollable))
        .first;
    final pos = tester.state<ScrollableState>(scrollable).position;
    pos.jumpTo(pos.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(pos.extentAfter, 0);
    final chromeTop = topOfFrameBottom(tester);
    final lastText = tester.getRect(
      find.descendant(of: page, matching: find.byType(Text)).last,
    );
    expect(
      lastText.bottom,
      lessThanOrEqualTo(chromeTop + 0.5),
      reason: 'last text ${lastText.bottom} vs chrome $chromeTop',
    );
    await teardownTree(tester);
  });
}
