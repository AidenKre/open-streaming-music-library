import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/features/player/player.dart';
import 'package:frontend/models/cover_size.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/services/app_settings.dart' show CoverStyle;
import 'package:frontend/ui/albums_page.dart';
import 'package:frontend/ui/artist_page.dart' show ArtistsPage;
import 'package:frontend/ui/common/cover.dart' show coverStyleProvider;
import 'package:frontend/ui/design/page_template.dart';

import '../helpers/fake_covers.dart';
import '../helpers/library_seed.dart' show SeedTrack, seedLibrary;
import '../helpers/osml_app.dart' show onGround;
import '../helpers/test_database.dart';
import 'browse_harness.dart';
import 'design/print_stage.dart' show useScreen;
import 'shell/signed_in_stage.dart' show drawMotion;

const _track = TrackUI(
  uuidId: 'a1',
  createdAt: 1,
  lastUpdated: 1,
  revision: 1,
  title: 'One',
  artist: 'Ann',
  album: 'Echoes',
  duration: 180,
  bitrateKbps: 320,
  sampleRateHz: 44100,
  channels: 2,
  hasAlbumArt: true,
  coverArtId: 70,
);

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

  testWidgets('on a phone 393 wide with 3 pixels to one the grid of albums '
      'loads the large thumbnail, the page of the player the small one, from '
      'which its cover is typed', (tester) async {
    useScreen(tester, size: const Size(393, 852), pixelRatio: 3);
    await db
        .update(db.trackmetadata)
        .write(
          const TrackmetadataCompanion(
            hasAlbumArt: Value(true),
            coverArtId: Value(70),
          ),
        );

    final inGrid = FakeCovers();
    await tester.pumpWidget(harness.wrap(const AlbumsPage(), covers: inGrid));
    await tester.pumpAndSettle();
    expect(
      [for (final load in inGrid.loads) (load.id, load.size)],
      [(70, CoverSize.large)],
    );
    await teardownTree(tester);

    final inPlayer = FakeCovers();
    await tester.pumpWidget(
      harness.wrap(
        onGround(.dark, const PlayerPage()),
        covers: inPlayer,
        overrides: [
          coverStyleProvider.overrideWithValue(CoverStyle.asciiFullColor),
        ],
      ),
    );
    harness.audio.showTrack(_track);
    await drawMotion(tester);
    expect(
      [for (final load in inPlayer.loads) (load.id, load.size)],
      [(70, CoverSize.small)],
    );
    await teardownTree(tester);
  });
}
