import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/features/album/album.dart';
import 'package:frontend/features/artist/artist.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/ui/album_ui.dart';
import 'package:frontend/models/ui/artist_ui.dart';
import 'package:frontend/repositories/browse_repository.dart';
import 'package:frontend/ui/get_info_page.dart';
import 'package:frontend/ui/navigation/library_routes.dart';
import 'package:frontend/ui/session_controller.dart';

import '../../helpers/library_seed.dart' show SeedTrack, seedLibrary;
import '../../helpers/signed_in_app.dart';
import '../../helpers/test_database.dart';
import '../browse_harness.dart';
import '../design/buttons.dart' show buttonNamed;
import '../fake_session_controls.dart';

late BrowseHarness _harness;

Future<BuildContext> _pumpHost(WidgetTester tester) async {
  late BuildContext hostContext;
  await tester.pumpWidget(
    _harness.wrap(
      signedInAppWith(
        Builder(
          builder: (context) {
            hostContext = context;
            return const Scaffold(body: Text('host'));
          },
        ),
      ),
      overrides: [
        sessionControlsProvider.overrideWithValue(FakeSessionControls()),
      ],
    ),
  );
  return hostContext;
}

/// The title of the page of an album, which is [name].
Finder _albumTitle(String name) => find.descendant(
  of: find.byType(AlbumPage),
  matching: find.bySemanticsLabel(name),
);

/// The title of the page of an artist, which is [name].
Finder _artistTitle(String name) => find.descendant(
  of: find.byType(ArtistPage),
  matching: find.bySemanticsLabel(name),
);

void main() {
  late AppDatabase db;

  setUp(() async {
    db = testDatabase();
    await seedLibrary(db, const [
      SeedTrack(
        uuid: 'u1',
        title: 'Song',
        artistId: 4,
        artist: 'Ann',
        albumId: 9,
        album: 'Ann - Singles',
        albumIsSingles: true,
      ),
      SeedTrack(
        uuid: 'u2',
        title: 'Sky',
        artistId: 4,
        artist: 'Ann',
        albumId: 10,
        album: 'Blue',
      ),
    ]);
    _harness = await BrowseHarness.create(db);
    addTearDown(_harness.dispose);
  });

  testWidgets('album detail carries album id and artist id; Singles title', (
    tester,
  ) async {
    final context = await _pumpHost(tester);
    openAlbumDetail(
      context,
      const AlbumUI(id: 9, artistId: 4, artist: 'Ann', isSingleGrouping: true),
    );
    await tester.pumpAndSettle();
    expect(_albumTitle('Ann - Singles'), findsOneWidget);
    expect(
      tester.widget<AlbumPage>(find.byType(AlbumPage)).album,
      const AlbumScope(artistId: 4, albumId: 9),
    );
    await teardownTree(tester);
  });

  testWidgets('a named album uses its name', (tester) async {
    final context = await _pumpHost(tester);
    openAlbumDetail(context, const AlbumUI(id: 10, artistId: 4, name: 'Blue'));
    await tester.pumpAndSettle();
    expect(_albumTitle('Blue'), findsOneWidget);
    await teardownTree(tester);
  });

  testWidgets('artist detail opens the page of that artist', (tester) async {
    final context = await _pumpHost(tester);
    openArtistDetail(context, const ArtistUI(id: 4, name: 'Ann'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<ArtistPage>(find.byType(ArtistPage)).artist.artistId,
      4,
    );
    await teardownTree(tester);
  });

  testWidgets('Get info opens the track inspector', (tester) async {
    final context = await _pumpHost(tester);
    final track = await tester.runAsync(
      () => BrowseRepository(_harness.db).getTrack('u1'),
    );
    expect(context.mounted, isTrue);
    openTrackInfo(context, track!);
    await tester.pumpAndSettle();
    expect(
      tester.widget<GetInfoPage>(find.byType(GetInfoPage)).track.uuidId,
      'u1',
    );
    await teardownTree(tester);
  });

  _libraryNow();
}

void _libraryNow() {
  testWidgets('a page has the name that the library holds, not the one its '
      'opener had', (tester) async {
    final host = await _pumpHost(tester);
    for (final (open, name, shown)
        in <(void Function(BuildContext), String, Finder)>[
          (
            (context) => openAlbumDetail(
              context,
              const AlbumUI(id: 10, artistId: 4, name: 'Old name'),
            ),
            'Blue',
            _albumTitle('Blue'),
          ),
          (
            (context) => openArtistDetail(
              context,
              const ArtistUI(id: 4, name: 'Old name'),
            ),
            'Ann',
            _artistTitle('Ann'),
          ),
        ]) {
      open(host);
      await tester.pump();
      expect(find.text('Old name'), findsNothing, reason: '$name: at first');
      await tester.pumpAndSettle();
      expect(shown, findsOneWidget, reason: name);
      expect(find.text('Old name'), findsNothing, reason: name);
      Navigator.of(host).pop();
      await tester.pumpAndSettle();
    }
    await teardownTree(tester);
  });

  testWidgets('an album or artist that has left the library gives way to a '
      'sentence', (tester) async {
    final host = await _pumpHost(tester);
    for (final (open, message, back)
        in <(void Function(BuildContext), String, Finder)>[
          (
            (context) => openAlbumDetail(
              context,
              const AlbumUI(id: 11, artistId: 4, name: 'Gone'),
            ),
            'This album is no longer in your library.',
            buttonNamed('Back'),
          ),
          (
            (context) =>
                openArtistDetail(context, const ArtistUI(id: 5, name: 'Gone')),
            'This artist is no longer in your library.',
            buttonNamed('Back'),
          ),
        ]) {
      open(host);
      await tester.pumpAndSettle();
      expect(find.text(message), findsOneWidget);
      expect(back, findsOneWidget, reason: message);
      Navigator.of(host).pop();
      await tester.pumpAndSettle();
    }
    await teardownTree(tester);
  });
}
