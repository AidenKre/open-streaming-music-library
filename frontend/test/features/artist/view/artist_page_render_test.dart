import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/artist/artist_viewmodel.dart';
import 'package:frontend/ui/common/downloaded_only_badge.dart';
import 'package:frontend/ui/common/item_cover.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/mouse.dart';
import '../../player/view/player_stage.dart' show nothingPlaying;
import 'artist_page_stage.dart';
import 'artist_render_stage.dart';

/// The page in the frame of the app, with the sample content of the approved
/// pages, at the places that they have.
void main() {
  setUpAll(loadAppFonts);

  _overviewTests();
  _besideQueueTests();
  _emptySectionTests();
  _nothingTests();
  _albumListTests();
  _songListTests();
  _scrolledTests();
  _sortMenuTests();
  _hoveredAlbumTests();
  _offlineTests();
}

/// The third track, which has the pointer on the approved wide pages.
final _hovered = approvedTracks[2].id;

Future<void> _hoverTrack(WidgetTester tester, Size window) async {
  if (window != wideWindow) return;
  await hoverOver(tester, artistRowOf(.tracks, _hovered));
}

/// Checks where the head of the overview stands.
void _expectHead(WidgetTester tester, Size window) {
  if (window == compactWindow) {
    expectButtonsAt(tester, const {
      'Play artist': Rect.fromLTWH(18, 60, 112, 44),
      'Shuffle artist': Rect.fromLTWH(140, 60, 124, 44),
    });
    expectTextsAt(tester, const {'Mira Velde': Offset(144, 17)});
    return;
  }
  expectButtonsAt(tester, const {
    'Play artist': Rect.fromLTWH(290, 222, 112, 44),
    'Shuffle artist': Rect.fromLTWH(412, 222, 136, 44),
  });
  expectTextsAt(tester, const {
    'LIBRARY  ·  ARTIST': Offset(292, 104),
    'MIRA VELDE': Offset(290, 118.2),
    'TRACKS': Offset(690, 96.7),
  });
}

void _overviewTests() {
  testWidgets('the overview stands as the approved pages have it', (
    tester,
  ) async {
    await drawArtist(
      tester,
      approvedOverview(),
      name: 'overview',
      prepare: (window) => _hoverTrack(tester, window),
      expectDrawn: (window) {
        _expectHead(tester, window);
        const totals = '5 albums · 7 singles · 56 tracks · 202 min';
        if (window == compactWindow) {
          expectTextsAt(tester, const {
            totals: Offset(18, 118),
            'ALBUMS': Offset(18, 158.1),
            'Salt and': Offset(20, 309),
            'Signal': Offset(20, 328),
            'SINGLES': Offset(18, 384.1),
            'Tin Lantern': Offset(94, 442),
            'TRACKS': Offset(18, 524.1),
            'Salt Line': Offset(18, 566),
            'Velvet Notes': Offset(18, 666),
          });
          return;
        }
        expectTextsAt(tester, const {
          totals: Offset(292, 188),
          'Salt Line': Offset(692, 152),
          'ALBUMS': Offset(64, 342.7),
          'Salt and Signal': Offset(64, 496),
          '2019 · 11 tracks': Offset(64, 515),
          'White Room': Offset(840, 496),
          'SINGLES': Offset(64, 544.7),
          'Tin Lantern': Offset(140, 600),
          'Small Hours': Offset(1016, 600),
        });
      },
    );
  });
}

void _besideQueueTests() {
  testWidgets('beside the docked queue the overview has four albums and three '
      'singles on a line, as on the approved page', (tester) async {
    await drawArtist(
      tester,
      approvedOverview(),
      name: 'docked',
      windows: const [wideWindow],
      isQueueOpen: true,
      prepare: (window) => _hoverTrack(tester, window),
      expectDrawn: (_) {
        expectButtonsAt(tester, const {
          'Play artist': Rect.fromLTWH(216, 222, 112, 44),
        });
        expectTextsAt(tester, const {
          'TRACKS': Offset(492, 96.7),
          'Night Glass': Offset(646, 496),
          'Harbour Bells': Offset(644, 600),
        });
        expect(artistRowOf(.albums, approvedAlbums[4].id), findsNothing);
        expect(artistRowOf(.singles, approvedSingles[3].id), findsNothing);
      },
    );
  });
}

void _emptySectionTests() {
  for (final (name, state, isPlaying, texts) in [
    (
      'no_albums',
      approvedOverview(hasAlbums: false),
      false,
      {
        compactWindow: const {
          'No albums': Offset(82, 208),
          'SINGLES': Offset(18, 274.1),
          'Tin Lantern': Offset(94, 332),
          'TRACKS': Offset(18, 414.1),
        },
        wideWindow: const {
          'No albums': Offset(126, 400),
          'SINGLES': Offset(64, 460.7),
        },
      },
    ),
    (
      'no_singles',
      approvedOverview(hasSingles: false),
      true,
      {
        compactWindow: const {
          'No singles': Offset(82, 434),
          'TRACKS': Offset(18, 500.1),
        },
        wideWindow: const {'No singles': Offset(126, 602)},
      },
    ),
  ]) {
    testWidgets('an artist with $name stands as the approved pages have it', (
      tester,
    ) async {
      await drawArtist(
        tester,
        state,
        name: name,
        player: isPlaying ? null : nothingPlaying(),
        prepare: (window) =>
            _hoverTrack(tester, isPlaying ? window : compactWindow),
        expectDrawn: (window) {
          _expectHead(tester, window);
          expectTextsAt(tester, texts[window]!);
        },
      );
    });
  }
}

void _nothingTests() {
  testWidgets('an artist with nothing stands as the approved pages have it', (
    tester,
  ) async {
    await drawArtist(
      tester,
      approvedOverview(hasAlbums: false, hasSingles: false),
      name: 'nothing',
      player: nothingPlaying(),
      expectDrawn: (window) {
        _expectHead(tester, window);
        expectTextsAt(
          tester,
          window == compactWindow
              ? const {
                  'No albums': Offset(82, 208),
                  'No singles': Offset(82, 324),
                  'No tracks': Offset(82, 440),
                }
              : const {
                  'No tracks': Offset(752, 160),
                  'No albums': Offset(126, 400),
                  'No singles': Offset(126, 518),
                },
        );
      },
    );
  });
}

void _albumListTests() {
  testWidgets('the full list of albums has its covers at the places of the '
      'approved pages', (tester) async {
    await drawArtist(
      tester,
      approvedList(.albums),
      name: 'albums',
      expectDrawn: (window) {
        final covers = [
          for (final album in approvedAlbums)
            tester.getRect(
              find.descendant(
                of: artistRowOf(.albums, album.id),
                matching: find.byType(ItemCover),
              ),
            ),
        ];
        expect(
          [for (final cover in covers) cover.left.round()],
          window == compactWindow
              ? [22, 202, 22, 202, 22]
              : [56, 290, 524, 758, 992],
        );
        expect(
          covers.first.width,
          closeTo(window == compactWindow ? 166 : 206, 0.1),
        );
      },
    );
  });
}

void _songListTests() {
  for (final (section, first) in [
    (ArtistSection.singles, 'Tin Lantern'),
    (ArtistSection.tracks, 'Salt Line'),
  ]) {
    testWidgets('the full list of ${section.name} stands as the approved pages '
        'have it', (tester) async {
      await drawArtist(
        tester,
        approvedList(section),
        name: section.name,
        prepare: (window) async {
          if (window == compactWindow) return;
          final rows = section == .singles ? approvedSingles : approvedTracks;
          await hoverOver(tester, artistRowOf(section, rows[2].id));
        },
        expectDrawn: (window) {
          final isCompact = window == compactWindow;
          expectButtonsAt(tester, {
            'Play ${section.name}': isCompact
                ? const Rect.fromLTWH(14, 132, 112, 44)
                : const Rect.fromLTWH(48, 190, 112, 44),
          });
          expectTextsAt(tester, {
            section.name.toUpperCase(): isCompact
                ? const Offset(18, 56.8)
                : const Offset(165.6, 65.5),
          });
          final [name, ...] = linesReading(tester, first);
          expect(name.left, closeTo(isCompact ? 68 : 104, 3));
        },
      );
    });
  }
}

void _scrolledTests() {
  testWidgets('the slim head has the name of the artist while the overview is '
      'scrolled', (tester) async {
    await drawArtist(
      tester,
      approvedOverview(),
      name: 'scrolled',
      windows: const [compactWindow],
      prepare: (_) =>
          scrollArtistTo(tester, artistScroll(tester).maxScrollExtent),
      expectDrawn: (_) {
        expectTextsAt(tester, const {'Mira Velde': Offset(144, 17)});
        expect(
          find.bySemanticsLabel('Play artist').hitTestable(),
          findsNothing,
        );
        expect(artistRowOf(.tracks, approvedTracks[11].id), findsOneWidget);
      },
    );
  });
}

void _sortMenuTests() {
  testWidgets('the menu of the orders opens below its button', (tester) async {
    await drawArtist(
      tester,
      approvedList(.albums),
      name: 'sort_menu',
      windows: const [compactWindow],
      prepare: (_) async {
        await tester.tap(find.bySemanticsLabel('Sort: Year').hitTestable());
        await tester.pumpAndSettle();
      },
      expectDrawn: (_) => expect(linesReading(tester, 'SORT BY'), hasLength(1)),
    );
  });
}

void _hoveredAlbumTests() {
  testWidgets('an album under the pointer keeps its play button free of the '
      'other two', (tester) async {
    await drawArtist(
      tester,
      approvedOverview(),
      name: 'hovered_album',
      windows: const [wideWindow],
      prepare: (_) =>
          hoverOver(tester, artistRowOf(.albums, approvedAlbums[1].id)),
      expectDrawn: (_) {
        expect(linesReading(tester, 'PLAY NEXT'), hasLength(1));
        expect(linesReading(tester, '+ QUEUE'), hasLength(1));
      },
    );
  });
}

void _offlineTests() {
  testWidgets('offline the page says that it shows only what is downloaded', (
    tester,
  ) async {
    await drawArtist(
      tester,
      approvedOverview(tabName: 'Search', isOffline: true),
      name: 'offline',
      expectDrawn: (window) {
        final badge = tester.getRect(find.byType(DownloadedOnlyBadge));
        final [albums, ...] = linesReading(tester, 'ALBUMS');
        expect(badge.bottom, lessThan(albums.top));
        if (window == wideWindow) {
          expect(linesReading(tester, 'SEARCH  ·  ARTIST'), hasLength(1));
        }
      },
    );
  });
}
