import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/recently_added/recently_added.dart';
import 'package:frontend/features/recently_added/recently_added_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/condition_texts.dart';
import 'package:frontend/ui/common/downloaded_chip.dart';

import '../../../helpers/app_fonts.dart';
import '../../../ui/shell/sample_app_frame.dart'
    show drawInSampleFrame, expectButtonsAt, expectTextsAt;
import '../fake_recently_added_commands.dart';
import 'recently_added_page_stage.dart';
import 'recently_added_render_stage.dart';

/// The page in the frame of the app, with the sample content of the approved
/// pages. What stands below the row with Play and Shuffle, which these do not
/// have, stands lower than there by the height of that row.
void main() {
  setUpAll(loadAppFonts);

  _overviewTests();
  _scrolledTests();
  _albumTests();
  _artistTests();
  _hoveredArtistTests();
  _besideQueueTests();
  _sortMenuTests();
  _emptyTests();
  _endTests();
  _sectionTests();
}

/// Checks where the head of the page stands.
void _expectHead(WidgetTester tester, Size window) {
  final isCompact = window == compactWindow;
  expectTextsAt(tester, {
    'RECENTLY ADDED': isCompact
        ? const Offset(18, 56.8)
        : const Offset(165.6, 65.5),
    '23 albums · newest first': isCompact
        ? const Offset(18, 108)
        : const Offset(48, 143),
    'ARTISTS': isCompact ? const Offset(67.2, 147) : const Offset(139.2, 203),
    'TRACKS': isCompact ? const Offset(309.2, 147) : const Offset(465.2, 203),
  });
}

void _overviewTests() {
  testWidgets('All stands as the approved pages have it, below Play and '
      'Shuffle', (tester) async {
    await drawAdded(
      tester,
      approvedOverview,
      name: 'all',
      prepare: (window) async {
        if (window == compactWindow) return;
        await hoverAddedRow(
          tester,
          addedRowOf(.albums, approvedAlbums[2].row.id),
        );
      },
      expectDrawn: (window) {
        _expectHead(tester, window);
        expectTextsAt(
          tester,
          window == compactWindow
              ? const {
                  'ALBUMS': Offset(18, 408.1 + 56),
                  'last month': Offset(18, 386 + 56),
                  'Engines': Offset(294, 367 + 56),
                  'White Room': Offset(20, 551 + 56),
                  'yesterday': Offset(127, 607 + 56),
                }
              : const {
                  'Tessel Grey': Offset(122, 316 + 56),
                  'Added last month': Offset(122, 336 + 56),
                  'Lantern Coast': Offset(1050, 316 + 56),
                  'ALBUMS': Offset(48, 382.7 + 56),
                  'White Room': Offset(50, 578 + 56),
                  'Added 2 weeks ago': Offset(834, 616 + 56),
                },
        );
      },
    );
  });
}

void _scrolledTests() {
  testWidgets('the singles and tracks of All stand as the approved scrolled '
      'pages have them', (tester) async {
    final single = addedRowOf(.singles, approvedSingles.first.row.id);
    await drawAdded(
      tester,
      approvedOverview,
      name: 'all_scrolled',
      prepare: (window) async {
        final top = window == compactWindow ? 62.0 : 142.0;
        await scrollAddedTo(tester, tester.getRect(single).top - top);
        if (window == compactWindow) return;
        await hoverAddedRow(
          tester,
          addedRowOf(.tracks, approvedTracks[2].row.id),
        );
      },
      expectDrawn: (window) => expectTextsAt(
        tester,
        window == compactWindow
            ? const {
                'SINGLES': Offset(18, 30.1),
                'Low Tide Radio': Offset(68, 121),
                'TRACKS': Offset(18, 288.1),
                'Silver Road': Offset(68, 327),
                'Velvet Radio': Offset(68, 639),
              }
            : const {
                'SINGLES': Offset(48, 102.7),
                'Small Hours': Offset(1014, 151),
                'TRACKS': Offset(48, 230.7),
                'Silver Road': Offset(102, 283),
                'Added today': Offset(1045, 293),
                'Soft Static': Offset(102, 647),
              },
      ),
    );
  });
}

void _albumTests() {
  testWidgets('the tab of the albums stands as the approved pages have it, '
      'below Play and Shuffle', (tester) async {
    await drawAdded(
      tester,
      addedState(content: listOf(.albums, rows: approvedAlbums)),
      name: 'albums',
      prepare: (window) async {
        if (window == compactWindow) return;
        await hoverAddedRow(
          tester,
          addedRowOf(.albums, approvedAlbums[2].row.id),
        );
      },
      expectDrawn: (window) {
        final isCompact = window == compactWindow;
        _expectHead(tester, window);
        expectButtonsAt(tester, {
          'Sort: Date added': isCompact
              ? const Rect.fromLTWH(14, 190, 192, 44)
              : const Rect.fromLTWH(874, 190, 192, 44),
        });
        expectTextsAt(
          tester,
          isCompact
              ? const {
                  'White Room': Offset(68, 253 + 56),
                  'Signal Fires': Offset(68, 305 + 56),
                }
              : const {
                  'White Room': Offset(102, 253 + 56),
                  'Added today': Offset(1045, 263 + 56),
                  'Signal Fires': Offset(102, 305 + 56),
                  'Added yesterday': Offset(1009, 315 + 56),
                },
        );
      },
    );
  });
}

void _artistTests() {
  testWidgets('the tab of the artists says at the right of a wide row when '
      'each came', (tester) async {
    await drawAdded(
      tester,
      addedState(content: listOf(.artists, rows: approvedArtists), count: 5),
      name: 'artists',
      expectDrawn: (window) {
        final row = tester.getRect(
          addedRowOf(.artists, approvedArtists.first.row.id),
        );
        final [added] = window == compactWindow
            ? linesReading(tester, 'last month')
            : linesReading(tester, 'Added last month');
        expect(added.left > row.center.dx, window == wideWindow);
      },
    );
  });
}

void _hoveredArtistTests() {
  testWidgets('a hovered artist of All shows its buttons below its words, '
      'which stay', (tester) async {
    await drawAdded(
      tester,
      approvedOverview,
      name: 'hovered_artist',
      windows: const [wideWindow],
      prepare: (_) => hoverAddedRow(
        tester,
        addedRowOf(.artists, approvedArtists[2].row.id),
      ),
      expectDrawn: (_) {
        final [button] = linesReading(tester, 'PLAY NEXT');
        final tile = addedRowOf(.artists, approvedArtists[2].row.id);
        expect(wordsIn(tester, tile), containsAll(['Oda Brink', '...']));
        expect(button.top, greaterThan(336 + 56 + 14));
      },
    );
  });
}

void _besideQueueTests() {
  testWidgets('beside the docked queue a line of All has as many cards as '
      'fit', (tester) async {
    await drawAdded(
      tester,
      approvedOverview,
      name: 'docked',
      windows: const [wideWindow],
      isQueueOpen: true,
      expectDrawn: (_) {
        expect(addedRowOf(.artists, approvedArtists[2].row.id), findsOneWidget);
        expect(addedRowOf(.artists, approvedArtists[3].row.id), findsNothing);
        expect(addedRowOf(.albums, approvedAlbums[3].row.id), findsOneWidget);
        expect(addedRowOf(.albums, approvedAlbums[4].row.id), findsNothing);
      },
    );
  });
}

void _sortMenuTests() {
  testWidgets('the orders of a tab open below its button', (tester) async {
    await drawAdded(
      tester,
      addedState(content: listOf(.albums, rows: approvedAlbums)),
      name: 'sort_menu',
      windows: const [compactWindow],
      prepare: (_) async {
        await pressButton(tester, 'Sort: Date added');
        await tester.pumpAndSettle();
      },
      expectDrawn: (_) => expect(linesReading(tester, 'SORT BY'), hasLength(1)),
    );
  });
}

void _emptyTests() {
  for (final (name, message, isDownloadedOnly) in const [
    ('empty', 'No albums yet', false),
    ('empty_downloaded', 'No downloaded albums', true),
  ]) {
    testWidgets('$name says why there is nothing, below the tabs and the '
        'filter', (tester) async {
      await drawAdded(
        tester,
        withoutRows(
          EmptyStatus(message: message),
          tab: .albums,
          isDownloadedOnly: isDownloadedOnly,
        ),
        name: name,
        expectDrawn: (_) {
          final [words] = linesReading(tester, message);
          expect(
            words.top,
            greaterThan(tester.getRect(find.byType(DownloadedChip)).bottom),
          );
        },
      );
    });
  }
}

void _endTests() {
  for (final (name, status, words) in const [
    ('end_loading', LoadingStatus(), 'Loading more…'),
    (
      'end_failed',
      ErrorStatus(message: libraryRowsFailedMessage, canRetry: true),
      libraryRowsFailedMessage,
    ),
  ]) {
    testWidgets('$name stands below the last row of a tab', (tester) async {
      final last = approvedAlbums[4].row.id;
      await drawAdded(
        tester,
        addedState(
          content: listOf(.albums, rows: [...approvedAlbums.take(5)]),
          moreStatus: status,
        ),
        name: name,
        expectDrawn: (_) {
          final end = tester.getRect(find.text(words));
          expect(
            end.top,
            greaterThan(tester.getRect(addedRowOf(.albums, last)).bottom),
          );
        },
      );
    });
  }
}

void _sectionTests() {
  testWidgets('the section for Home stands in a narrow column', (tester) async {
    await drawInSampleFrame(
      tester,
      Align(
        alignment: .topLeft,
        child: Padding(
          padding: const EdgeInsets.all(40),
          child: SizedBox(
            width: 336,
            child: RecentlyAddedSection(onSeeAll: () {}),
          ),
        ),
      ),
      page: 'recently_added',
      name: 'section',
      tab: .home,
      windows: const [wideWindow],
      covers: {
        0,
        for (final track in approvedTracks.take(4)) ?track.row.coverArtId,
      },
      overrides: [
        recentlyAddedSectionStateProvider.overrideWithBuild(
          (_, _) => addedState(content: listOf(.tracks, rows: approvedTracks)),
        ),
        recentlyAddedSectionCommandsProvider.overrideWithValue(
          FakeRecentlyAddedCommands(),
        ),
      ],
      expectDrawn: (_) {
        expect(linesReading(tester, 'Still Bridge'), hasLength(1));
        expect(linesReading(tester, 'Open Lines'), isEmpty);
      },
    );
  });
}
