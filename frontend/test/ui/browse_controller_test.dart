import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/session_service.dart';
import 'package:frontend/ui/albums_page.dart';
import 'package:frontend/ui/browse/browse_pages.dart';
import 'package:frontend/ui/browse_controller.dart';
import 'package:frontend/ui/session_controller.dart';
import 'package:frontend/ui/tracks_page.dart';

import '../helpers/fake_session_service.dart';
import '../helpers/frame_parts.dart';
import '../helpers/library_seed.dart' show SeedTrack, seedLibrary;
import '../helpers/signed_in_app.dart';
import '../helpers/stub_track_sync.dart';
import '../helpers/test_database.dart';
import 'browse_harness.dart';
import 'fake_session_controls.dart';
import 'fake_track_selection_controls.dart';

class _FakeBrowse implements BrowseControls {
  int refreshes = 0;
  @override
  Future<void> refreshLibrary() async => refreshes++;
}

late BrowseHarness _harness;
late _FakeBrowse _browse;

Future<void> _pump(WidgetTester tester, Widget page) async {
  await tester.pumpWidget(
    _harness.wrap(
      page,
      overrides: [
        browseControlsProvider.overrideWithValue(_browse),
        sessionControlsProvider.overrideWithValue(FakeSessionControls()),
      ],
    ),
  );
  await tester.pumpAndSettle();
}

/// Pages ask their controller to refresh the library; they never
/// call the sync notifier themselves.
void main() {
  late AppDatabase db;

  setUp(() async {
    db = testDatabase();
    await seedLibrary(db, const [
      SeedTrack(
        uuid: 'u1',
        title: 'Song',
        artistId: 1,
        artist: 'Ann',
        albumId: 2,
        album: 'Air',
      ),
    ]);
    _harness = await BrowseHarness.create(db);
    addTearDown(_harness.dispose);
    _browse = _FakeBrowse();
  });

  // The session host runs the initial sync; only the creation of a Tracks
  // browse route refreshes.
  for (final (name, page, expected) in [
    ('Tracks browse', const TracksBrowsePage() as Widget, 1),
    ('Artists browse', const ArtistsBrowsePage(), 0),
    ('Albums browse', const AlbumsBrowsePage(), 0),
    (
      'artist detail (albums)',
      const Scaffold(body: AlbumsPage(artistId: 1)),
      0,
    ),
    (
      'album detail',
      const Scaffold(
        body: TracksPage.album(AlbumScope(artistId: 1, albumId: 2)),
      ),
      0,
    ),
  ]) {
    testWidgets('$name refreshes the library $expected time(s) when created', (
      tester,
    ) async {
      await _pump(tester, page);
      expect(_browse.refreshes, expected);
      // Rebuilds do not add network work.
      await tester.pump(const Duration(seconds: 1));
      expect(_browse.refreshes, expected);
      await teardownTree(tester);
    });
  }

  // Manage library's track picker is a whole-library Tracks list in
  // selection mode, and opening it starts no library sync. Its rows are the
  // live device library, so a sync started elsewhere still updates them.
  testWidgets('the Manage library track picker starts no library sync', (
    tester,
  ) async {
    final selection = FakeTrackSelectionControls();
    addTearDown(selection.dispose);
    await _pump(
      tester,
      Scaffold(body: TracksPage(browseAll: true, selection: selection)),
    );
    expect(find.text('Song'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    expect(_browse.refreshes, 0);
    await teardownTree(tester);
  });

  testWidgets('opening Tracks browse from Home refreshes; leaving its tab '
      'and coming back does not', (tester) async {
    await _pump(tester, signedInApp());
    expect(_browse.refreshes, 0);
    await tester.tap(find.text('Tracks'));
    await tester.pumpAndSettle();
    expect(_browse.refreshes, 1);
    await tapFrameTab(tester, 'Home');
    await tapFrameTab(tester, 'Library');
    expect(find.byType(TracksBrowsePage), findsOneWidget);
    expect(_browse.refreshes, 1);
    await teardownTree(tester);
  });

  // One model entry for a catalog sync.
  test('refreshLibrary goes through SessionService.syncLibrary', () async {
    late FakeSessionService service;
    final container = ProviderContainer(
      overrides: [
        sessionServiceProvider.overrideWith(
          (ref) => service = FakeSessionService(),
        ),
      ],
    );
    addTearDown(container.dispose);
    await container.read(browseControlsProvider).refreshLibrary();
    expect(service.syncs, 1);
  });

  test('BrowseController.refreshLibrary runs a catalog sync', () async {
    final sync = RecordingTrackSync();
    final container = ProviderContainer(
      overrides: [trackSyncProvider.overrideWith(() => sync)],
    );
    addTearDown(container.dispose);
    await container.read(trackSyncProvider.future);
    await container.read(browseControlsProvider).refreshLibrary();
    expect(sync.syncs, 1);
  });
}
