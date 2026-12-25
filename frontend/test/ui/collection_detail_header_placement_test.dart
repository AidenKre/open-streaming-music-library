// The collection action header appears only on an artist's album grid,
// above the content, never on browse-all
// Artists/Albums/Tracks, and its states come from the real availability
// predicate.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/services/library_actions.dart';
import 'package:frontend/ui/albums_page.dart';
import 'package:frontend/ui/browse/browse_pages.dart';
import 'package:frontend/ui/downloaded_tracks_page.dart';
import 'package:frontend/ui/tracks_page.dart';
import 'package:frontend/ui/widgets/collection_action_header.dart';

import '../helpers/fake_library_actions.dart';
import '../helpers/library_seed.dart' show SeedTrack, seedLibrary;
import '../helpers/test_database.dart';
import 'browse_harness.dart';

void main() {
  late AppDatabase db;
  late BrowseHarness harness;
  late FakeLibraryActions actions;

  // Artist 1: album 2 (k1 downloaded, k2 not), album 3 (nothing downloaded).
  const seed = [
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
    ),
    SeedTrack(
      uuid: 'r1',
      title: 'Rain One',
      artistId: 1,
      artist: 'Ann',
      albumId: 3,
      album: 'Rain',
      trackNumber: 1,
    ),
  ];

  setUp(() async {
    db = testDatabase();
    await seedLibrary(db, seed);
    harness = await BrowseHarness.create(db);
    addTearDown(harness.dispose);
    actions = FakeLibraryActions();
  });

  Future<void> pump(
    WidgetTester tester,
    Widget page, {
    bool offline = false,
  }) async {
    await tester.pumpWidget(
      harness.wrap(
        Scaffold(body: page),
        offline: offline,
        overrides: [libraryActionsProvider.overrideWithValue(actions)],
      ),
    );
    await tester.pumpAndSettle();
  }

  group('browse-all modes never show it', () {
    for (final (label, page) in <(String, Widget)>[
      ('Tracks browse page', const TracksBrowsePage()),
      ('Albums browse page', const AlbumsBrowsePage()),
      ('Artists browse page', const ArtistsBrowsePage()),
      ('Downloaded tracks page', const DownloadedTracksPage()),
      ('TracksPage', const TracksPage()),
      ('AlbumsPage(browseAll)', const AlbumsPage(browseAll: true)),
    ]) {
      testWidgets(label, (tester) async {
        await pump(tester, page);
        expect(find.byType(CollectionActionHeader), findsNothing);
        expect(
          find.bySemanticsLabel(RegExp(r'^(Play|Shuffle) (album|artist)$')),
          findsNothing,
        );
        await teardownTree(tester);
      });
    }
  });
}
