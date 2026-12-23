import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/ui/albums_page.dart';
import 'package:frontend/ui/artist_page.dart' show ArtistsPage;
import 'package:frontend/ui/widgets/cover_art_image.dart';

import '../helpers/library_seed.dart' show SeedTrack, seedLibrary;
import '../helpers/test_database.dart';
import 'browse_harness.dart';

void main() {
  late AppDatabase db;
  late BrowseHarness harness;

  setUp(() async {
    db = testDatabase(closeAtEnd: false);
    await seedLibrary(db, const [
      SeedTrack(
        uuid: 'a1',
        title: 'One',
        artistId: 1,
        artist: 'Ann',
        albumId: 10,
        album: 'Echoes',
      ),
    ]);
    harness = await BrowseHarness.create(db);
  });

  tearDown(() async {
    await harness.dispose();
    await db.close();
  });

  for (final page in const [AlbumsPage(), ArtistsPage()]) {
    testWidgets('the grid of $page loads its covers one screen ahead', (
      tester,
    ) async {
      await tester.pumpWidget(harness.wrap(page));
      await tester.pumpAndSettle();

      final grid = tester.widget<GridView>(find.byType(GridView));
      expect(grid.scrollCacheExtent, coverScrollCacheExtent);
      await teardownTree(tester);
    });
  }
}
