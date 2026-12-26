import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/library/library_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/library_shuffle.dart';
import 'package:frontend/ui/common/item_cover.dart';
import 'package:frontend/ui/design/menu.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/osml_themes.dart';
import '../../../helpers/typed_parts.dart';
import '../../../ui/design/buttons.dart' show buttonNamed;
import 'library_page_stage.dart';
import 'library_render_stage.dart';

/// The page in the frame of the app, with the sample content of the approved
/// pages. The head is at the places that they have it. The rows stand lower
/// than there, below Play and Shuffle.
void main() {
  setUpAll(loadAppFonts);

  _artistTests();
  _albumTests();
  _besideQueueTests();
  _sortMenuTests();
  _scrolledTests();
  _plainCoverTests();
  _hoveredAlbumTests();
  _searchTests();
  _filterTests();
  _statusTests();
  _listEndTests();
  _offTests();
  _largeTextTests();
}

final _artists = libraryState(rows: approvedArtists);
final _albums = libraryState(tab: .albums, rows: approvedAlbums);

/// Mira Velde, who has the pointer on the approved wide pages.
const _hovered = '1';

void _expectSpoken(WidgetTester tester, Iterable<String> words) {
  final spoken = spokenLabels(tester).join('\n');
  for (final word in words) {
    expect(spoken, contains(word));
  }
}

/// Checks the head of the page, with [order] on its button.
void _expectHead(WidgetTester tester, Size window, {required String order}) {
  if (window == compactWindow) {
    expectButtonsAt(tester, const {'Select': Rect.fromLTWH(274, 218, 100, 44)});
    expectTextsAt(tester, {
      'LIBRARY': const Offset(18, 15.4),
      'Artists': const Offset(24, 76),
      'Albums': const Offset(112.5, 76),
      'Singles': const Offset(191.5, 76),
      'Tracks': const Offset(280, 76),
      order: const Offset(28, 179),
      'Downloaded': const Offset(238, 179),
    });
    return;
  }
  expectButtonsAt(tester, const {'Select': Rect.fromLTWH(1134, 122, 106, 44)});
  expectTextsAt(tester, {
    'LIBRARY': const Offset(40, 68.8),
    'Artists': const Offset(232, 80),
    'Albums': const Offset(324.5, 80),
    'Singles': const Offset(407.5, 80),
    'Tracks': const Offset(500, 80),
    '6 artists · 23 albums · 7 singles · 219 tracks': const Offset(232, 108),
    'SORT': const Offset(42, 139),
    order: const Offset(104, 135),
    'FILTER': const Offset(316, 139),
    'Downloaded': const Offset(420, 137),
  });
}

/// Checks that a line that reads each of [words] begins so far from the left,
/// and that all of them stand below Play and Shuffle.
void _expectBelowPlay(WidgetTester tester, Map<String, double> words) {
  final play = tester.getRect(pagePlayRow);
  for (final MapEntry(key: text, value: left) in words.entries) {
    final lines = [
      for (final line in linesReading(tester, text))
        if (line.top > play.bottom) line.left,
    ];
    expect(lines, contains(closeTo(left, 3)), reason: text);
  }
}

void _artistTests() {
  for (final theme in osmlThemes.keys) {
    testWidgets('the artists stand as the approved pages have them, in the '
        '$theme theme', (tester) async {
      await drawLibrary(
        tester,
        _artists,
        name: 'artists_$theme',
        theme: theme,
        prepare: (window) async {
          if (window == wideWindow) await hoverLibraryRow(tester, _hovered);
        },
        expectDrawn: (window) {
          _expectHead(tester, window, order: 'Name A–Z');
          if (window == compactWindow) {
            expectTextsAt(tester, const {'6 artists': Offset(18, 231)});
            _expectBelowPlay(tester, const {
              'Halcyon Pier': 68,
              '6 albums': 68,
              '54 tracks · 194 min': 68,
              'Lantern Coast': 68,
            });
            return;
          }
          _expectBelowPlay(tester, const {
            'Halcyon Pier': 166,
            '6 albums · 54 tracks': 166,
            '194 min': 166,
            'Lantern Coast': 574,
            'Mira Velde': 982,
            '5 albums · 7 singles · 56 tracks': 982,
            '202 min': 982,
            'Oda Brink': 166,
          });
          for (final label in ['Play next', '+ Queue']) {
            expect(
              inLibraryRow(_hovered, find.bySemanticsLabel(label)),
              findsWidgets,
            );
          }
        },
      );
    });
  }
}

void _albumTests() {
  for (final theme in osmlThemes.keys) {
    testWidgets('the albums stand as the approved pages have them, in the '
        '$theme theme', (tester) async {
      await drawLibrary(
        tester,
        _albums,
        name: 'albums_$theme',
        theme: theme,
        expectDrawn: (window) {
          _expectHead(tester, window, order: 'Recently added');
          if (window == wideWindow) {
            _expectBelowPlay(tester, const {
              'White Room': 44,
              'Signal Fires': 207,
              'Long Division': 370,
              'Two Lamps': 533,
              'Weather Report': 696,
              'Ferry Songs': 859,
              'Grey Weather': 1022,
              'Northbound Light': 44,
            });
            return;
          }
          expectTextsAt(tester, const {'23 albums': Offset(18, 231)});
          expectButtonsAt(tester, const {
            'Shuffle library': Rect.fromLTWH(182, 8, 132, 44),
            'Settings': Rect.fromLTWH(322, 8, 52, 44),
          });
          _expectBelowPlay(tester, const {
            'White Room': 20,
            'Signal Fires': 200,
          });
          final cover = tester.getRect(
            inLibraryRow('23', find.byType(ItemCover)),
          );
          expect(cover.left, closeTo(22, 3));
          expect(cover.width, closeTo(166, 3));
        },
      );
    });
  }
}

void _besideQueueTests() {
  testWidgets('beside the docked queue two artists stand on a line, as on the '
      'approved page', (tester) async {
    await drawLibrary(
      tester,
      _artists,
      name: 'artists_docked',
      windows: const [wideWindow],
      isQueueOpen: true,
      prepare: (_) => hoverLibraryRow(tester, _hovered),
      expectDrawn: (_) {
        final [first, second, third] = [
          for (final artist in approvedArtists.take(3))
            tester.getRect(libraryRowOf(artist.id)),
        ];
        expect(first.left, closeTo(48, 3));
        expect(first.width, inInclusiveRange(359.9, 376.1));
        expect(second.top, first.top);
        expect(third.left, first.left);
      },
    );
  });

  testWidgets('beside the docked queue five albums stand on a line, as on the '
      'approved page', (tester) async {
    await drawLibrary(
      tester,
      _albums,
      name: 'albums_docked',
      windows: const [wideWindow],
      isQueueOpen: true,
      expectDrawn: (_) {
        final covers = [
          for (final album in approvedAlbums.take(6))
            tester.getRect(inLibraryRow(album.id, find.byType(ItemCover))),
        ];
        for (final (index, left) in const [46, 209, 372, 535, 698].indexed) {
          expect(covers[index].left, closeTo(left, 0.1));
          expect(covers[index].width, closeTo(140, 0.1));
          expect(covers[index].top, covers.first.top);
        }
        expect(covers[5].left, covers.first.left);
        expect(covers[5].top, greaterThan(covers.first.bottom));
      },
    );
  });
}

void _sortMenuTests() {
  testWidgets('the open menu of the orders stands where the approved pages '
      'have it', (tester) async {
    await drawLibrary(
      tester,
      _albums,
      name: 'albums_sort',
      prepare: (_) async {
        await tester.tap(buttonNamed('Recently added'));
        await tester.pumpAndSettle();
      },
      expectDrawn: (window) {
        expect(find.byType(Menu), findsOneWidget);
        final (:caption, :first) = window == compactWindow
            ? (caption: const Offset(34, 228), first: const Offset(70, 267))
            : (caption: const Offset(110, 184), first: const Offset(146, 223));
        expectTextsAt(tester, {
          'SORT BY': caption,
          'Recently added': first,
          'Title': first + const Offset(0, 44),
          'Artist': first + const Offset(0, 88),
          'Year': first + const Offset(0, 132),
          'Recently played': first + const Offset(0, 176),
        });
      },
    );
  });
}

void _scrolledTests() {
  testWidgets('scrolled, the whole head goes away with the artists', (
    tester,
  ) async {
    int linesOfHead() => const [
      'LIBRARY',
      'Artists',
      'Albums',
      'Singles',
      'Tracks',
      '6 artists · 23 albums · 7 singles · 219 tracks',
      'SORT',
      'Name A–Z',
      'FILTER',
      'Downloaded',
    ].where((text) => linesReading(tester, text).isNotEmpty).length;

    await drawLibrary(
      tester,
      _artists,
      name: 'artists_scrolled',
      windows: const [wideWindow],
      // Two artists on a line, as on the approved page.
      isQueueOpen: true,
      prepare: (_) async {
        expect(linesOfHead(), 10);
        await scrollLibraryToEnd(tester);
        await hoverLibraryRow(tester, _hovered);
      },
      expectDrawn: (_) {
        expect(linesOfHead(), 0);
        expect(pagePlayRow, findsNothing);
        expect(libraryRowOf(approvedArtists.last.id), findsOneWidget);
      },
    );
  });
}

void _plainCoverTests() {
  testWidgets('the albums with plain pictures as covers', (tester) async {
    await drawLibrary(
      tester,
      _albums,
      name: 'albums_plain',
      windows: const [compactWindow],
      coverStyle: .plain,
      expectDrawn: (_) =>
          expect(inLibraryRow('23', find.byType(RawImage)), findsWidgets),
    );
  });
}

void _hoveredAlbumTests() {
  testWidgets('a hovered album has Play next and + Queue', (tester) async {
    await drawLibrary(
      tester,
      _albums,
      name: 'albums_hovered',
      windows: const [wideWindow],
      prepare: (_) => hoverLibraryRow(tester, '22'),
      expectDrawn: (_) {
        for (final label in ['Play next', '+ Queue', 'More']) {
          expect(
            inLibraryRow('22', find.bySemanticsLabel(label)),
            findsWidgets,
          );
        }
      },
    );
  });
}

void _searchTests() {
  testWidgets('a search text that nothing matches', (tester) async {
    const message = 'No results for “quasar”.';
    await drawLibrary(
      tester,
      withoutRows(
        const EmptyStatus(message: message),
        tab: .albums,
        searchText: 'quasar',
        counts: noCounts,
      ),
      name: 'albums_no_match',
      expectDrawn: (window) {
        _expectSpoken(tester, [message]);
        expect(linesReading(tester, 'quasar'), hasLength(1));
        const all = '0 artists · 0 albums · 0 singles · 0 tracks';
        expect(
          linesReading(tester, window == wideWindow ? all : '0 albums'),
          hasLength(1),
        );
      },
    );
  });
}

void _filterTests() {
  testWidgets('the page with the Downloaded chip on', (tester) async {
    final rows = approvedAlbums.take(3).toList();
    await drawLibrary(
      tester,
      libraryState(
        tab: .albums,
        rows: rows,
        isDownloadedOnly: true,
        counts: const {.artists: 2, .albums: 3, .singles: 0, .tracks: 9},
      ),
      name: 'albums_downloaded',
      expectDrawn: (_) {
        expect(
          tester.getSemantics(find.bySemanticsLabel('Downloaded').first),
          isSemantics(isChecked: true),
        );
        expect(libraryRowOf(rows.last.id), findsOneWidget);
      },
    );
  });
}

void _statusTests() {
  for (final (name, status, says) in const [
    ('loading', LoadingStatus(), 'Loading'),
    (
      'failed',
      ErrorStatus(message: "Couldn't load your library.", canRetry: true),
      "Couldn't load your library.",
    ),
  ]) {
    testWidgets('the page without rows, $name', (tester) async {
      await drawLibrary(
        tester,
        withoutRows(status),
        name: name,
        expectDrawn: (_) => _expectSpoken(tester, [says]),
      );
    });
  }
}

void _listEndTests() {
  for (final (name, more, says) in const [
    ('loading', LoadingStatus(), 'Loading more…'),
    (
      'failed',
      ErrorStatus(message: libraryRowsFailedMessage, canRetry: true),
      libraryRowsFailedMessage,
    ),
  ]) {
    testWidgets('the end of the artists read so far, $name', (tester) async {
      await drawLibrary(
        tester,
        libraryState(rows: approvedArtists, moreStatus: more),
        name: 'end_$name',
        prepare: (_) => scrollLibraryToEnd(tester),
        expectDrawn: (_) {
          _expectSpoken(tester, [says]);
          expect(libraryRowOf(approvedArtists.last.id), findsOneWidget);
        },
      );
    });
  }
}

void _offTests() {
  testWidgets('offline, with nothing that can play', (tester) async {
    const reason = 'Nothing here plays offline.';
    await drawLibrary(
      tester,
      libraryState(
        rows: [
          for (final artist in approvedArtists.take(3))
            artistRow(
              artist.id,
              artist.name,
              cover: artist.coverArtId,
              facts: artist.facts,
              canPlay: false,
            ),
        ],
        canPlay: false,
        playOffReason: reason,
        canRefresh: false,
        shuffleLibrary: const LibraryShuffle(
          label: 'Shuffle downloaded',
          offReason: reason,
        ),
      ),
      name: 'artists_cannot_play',
      isOffline: true,
      expectDrawn: (_) => _expectSpoken(tester, [reason]),
    );
  });
}

void _largeTextTests() {
  testWidgets('the artists on a phone with the text at 130%', (tester) async {
    await drawLibrary(
      tester,
      _artists,
      name: 'artists',
      windows: const [compactWindow],
      textScale: 1.3,
      expectDrawn: (_) {
        final name = find.bySemanticsLabel(RegExp('^Artist, Halcyon Pier'));
        expect(name, findsWidgets);
        expect(linesReading(tester, '54 tracks · 194 min'), hasLength(1));
      },
    );
  });
}
