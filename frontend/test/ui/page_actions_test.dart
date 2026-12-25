import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/playable_list.dart';
import 'package:frontend/playback/playback_requests.dart';
import 'package:frontend/services/library_actions.dart';
import 'package:frontend/ui/downloaded_tracks_page.dart';
import 'package:frontend/ui/search_page.dart';
import 'package:frontend/ui/tracks_page.dart';

import '../helpers/fake_library_actions.dart';
import '../helpers/library_seed.dart' show SeedTrack, seedLibrary;
import '../helpers/test_database.dart';
import 'browse_harness.dart';
import 'browse_search_driver.dart';

final _downloads = QueryList(
  ListQuery(
    kind: MediaKind.tracks,
    sort: LibrarySort.album,
    filter: LibraryFilter.downloaded,
  ),
);

/// Every row tap on today's pages goes to LibraryActionControls
/// (never to the queue player), with the right scope, list and filter.
void main() {
  late AppDatabase db;
  late BrowseHarness harness;
  late FakeLibraryActions actions;

  setUpAll(() {});

  setUp(() async {
    db = testDatabase();
    await seedLibrary(db, const [
      SeedTrack(
        uuid: 'k1',
        title: 'Kite One',
        artistId: 1,
        artist: 'Ann',
        albumId: 2,
        album: 'Air',
        trackNumber: 1,
        downloaded: true,
      ),
      SeedTrack(
        uuid: 'k2',
        title: 'Kite Two',
        artistId: 1,
        artist: 'Ann',
        albumId: 2,
        album: 'Air',
        trackNumber: 2,
        downloaded: true,
      ),
    ]);
    harness = await BrowseHarness.create(db);
    addTearDown(harness.dispose);
    actions = FakeLibraryActions();
  });

  Future<void> pump(WidgetTester tester, Widget page) async {
    await tester.pumpWidget(
      harness.wrap(
        page,
        overrides: [libraryActionsProvider.overrideWithValue(actions)],
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('album detail row tap plays the album query', (tester) async {
    await pump(
      tester,
      const Scaffold(
        body: TracksPage.album(AlbumScope(artistId: 1, albumId: 2)),
      ),
    );
    await tester.tap(find.text('Kite Two'));
    expect(actions.calls, ['playFrom k2']);
    expect(actions.lists, [
      QueryList(ListQuery.album(const AlbumScope(artistId: 1, albumId: 2))),
    ]);
    await teardownTree(tester);
  });

  testWidgets('root Tracks row tap plays the library query with the chip', (
    tester,
  ) async {
    await pump(tester, const Scaffold(body: TracksPage(browseAll: true)));
    await tester.tap(find.text('Downloaded'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Kite One'));
    expect(actions.calls, ['playFrom k1']);
    expect(actions.lists, [_downloads]);
    await teardownTree(tester);
  });

  testWidgets('root Tracks search row tap plays the result list', (
    tester,
  ) async {
    await pump(tester, const Scaffold(body: TracksPage(browseAll: true)));
    await searchFor(tester, 'kite');
    await tester.tap(find.text('Kite Two'));
    expect(actions.calls, ['playFromList k1,k2 @1 search']);
    await teardownTree(tester);
  });

  testWidgets('global Search song tap plays the result list', (tester) async {
    await pump(tester, const SearchPage());
    await searchFor(tester, 'kite');
    await tester.tap(find.text('Kite One'));
    expect(actions.calls, ['playFromList k1,k2 @0 search']);
    await teardownTree(tester);
  });

  testWidgets('Downloaded row tap plays the downloaded library query', (
    tester,
  ) async {
    await pump(tester, const DownloadedTracksPage());
    await tester.tap(find.text('Kite Two'));
    expect(actions.calls, ['playFrom k2']);
    expect(actions.lists, [_downloads]);
    await teardownTree(tester);
  });

  // The Downloaded page's row tap says so when playback does not start,
  // like every other row tap.
  testWidgets('a Downloaded row tap that does not start playback says so', (
    tester,
  ) async {
    actions.playOutcome = const RejectedUnplayableOffline();
    await pump(tester, const DownloadedTracksPage());
    expect(find.text('Nothing here plays offline.'), findsNothing);
    await tester.tap(find.text('Kite Two'));
    await tester.pumpAndSettle();
    expect(actions.calls, ['playFrom k2']);
    expect(actions.lists, [_downloads]);
    expect(find.text('Nothing here plays offline.'), findsOneWidget);
    await teardownTree(tester);
  });
}
