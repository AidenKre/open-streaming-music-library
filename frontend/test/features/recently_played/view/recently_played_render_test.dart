import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/recently_played/recently_played_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/ui/common/item_cover.dart';
import 'package:frontend/ui/common/play_shuffle_row.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/typed_parts.dart';
import '../../../ui/design/print_piece.dart' show targetsOf;
import 'recently_played_render_stage.dart';
import 'recently_played_stage.dart';

/// The page in the frame of the app, with the sample content of the approved
/// page. The head is at the places it has there. The sections stand lower, for
/// the Downloaded chip and Play and Shuffle are above them, and as far from
/// each other as there.
void main() {
  setUpAll(loadAppFonts);

  _compactTests();
  _wideTests();
  _besideQueueTests();
  _scrolledTests();
  _hoveredTests();
  _fullListTests();
  _statusTests();
  _listEndTests();
  _mixedTests();
  _largeTextTests();
  _sectionTests();
}

/// As far as a letter or a cover may stand from its approved place.
const _tolerance = 3.0;

Matcher _near(double value) => closeTo(value, _tolerance);

String _spoken(WidgetTester tester) => spokenLabels(tester).join('\n');

/// Where the heading [title] begins.
Offset _headingOf(WidgetTester tester, String title) =>
    linesReading(tester, title).single.topLeft;

/// Checks that the cover of the item [id] is [size] pixels wide and stands so
/// far from [heading], and its words below it, each on one line.
void _expectTile(
  WidgetTester tester,
  MediaKind kind,
  String id, {
  required Offset heading,
  required Offset cover,
  required double size,
  required double title,
}) {
  final drawn = tester.getRect(inPlayedRow(kind, id, find.byType(ItemCover)));
  expect(drawn.left, _near(heading.dx + cover.dx), reason: '$kind $id');
  expect(drawn.top, _near(heading.dy + cover.dy), reason: '$kind $id');
  expect(drawn.width, _near(size), reason: '$kind $id');

  final words = [
    for (final line in linesInWindow(tester, playedRowOf(kind, id)))
      if (line.rect.top > drawn.bottom) line.rect,
  ];
  expect(words, hasLength(2), reason: '$kind $id');
  expect(words.first.top, _near(heading.dy + title), reason: '$kind $id');
  if (kind == .artists) {
    expect(words.first.center.dx, _near(drawn.center.dx), reason: id);
    expect(words.last.center.dx, _near(drawn.center.dx), reason: id);
    expect(words.last.top, _near(heading.dy + title + 18), reason: id);
  } else {
    expect(words.first.left, _near(drawn.left - 2), reason: id);
    expect(words.last.top, _near(heading.dy + title + 19), reason: id);
  }
}

final _page = playedState(approvedLists());

void _compactTests() {
  testWidgets('the page stands on a phone as the approved one', (tester) async {
    await drawPlayed(
      tester,
      _page,
      name: 'overview',
      windows: const [compactWindow],
      expectDrawn: (_) {
        expectButtonsAt(tester, const {'Back': Rect.fromLTWH(10, 4, 95.8, 44)});
        expectTextsAt(tester, const {
          'RECENTLY PLAYED': Offset(18, 56.8),
          'Everything you played, newest first': Offset(18, 108),
        });

        final artists = _headingOf(tester, 'ARTISTS');
        expect(artists.dx, _near(18));
        expect(
          artists.dy,
          greaterThan(tester.getRect(find.byType(PlayShuffleRow)).bottom),
        );
        for (var index = 0; index < 4; index++) {
          _expectTile(
            tester,
            .artists,
            '${index + 1}',
            heading: artists,
            cover: Offset(13.5 + 87 * index, 48),
            size: 56,
            title: 114,
          );
        }
        expect(playedRowOf(.artists, '5'), findsNothing);

        final albums = _headingOf(tester, 'ALBUMS');
        expect(albums.dy - artists.dy, _near(164));
        for (final (index, id) in ['1', '23', '22'].indexed) {
          _expectTile(
            tester,
            .albums,
            id,
            heading: albums,
            cover: Offset(-2 + 124.0 * index, 44),
            size: 108,
            title: 164,
          );
        }
        expect(playedRowOf(.albums, '21'), findsNothing);
      },
    );
  });
}

void _scrolledTests() {
  testWidgets('the end of the page on a phone has the singles and five tracks '
      'as the approved one', (tester) async {
    await drawPlayed(
      tester,
      _page,
      name: 'overview_end',
      windows: const [compactWindow],
      prepare: (_) => scrollPlayedToEnd(tester),
      expectDrawn: (_) {
        final singles = _headingOf(tester, 'SINGLES');
        for (var index = 0; index < 3; index++) {
          _expectTile(
            tester,
            .singles,
            'single ${index + 1}',
            heading: singles,
            cover: Offset(-2 + 124.0 * index, 44),
            size: 108,
            title: 164,
          );
        }
        final tracks = _headingOf(tester, 'TRACKS');
        expect(tracks.dy - singles.dy, _near(214));
        for (final (index, (title, played)) in const [
          ('Night Drive', 'Playing'),
          ('Salt Line', '5:59 PM'),
          ('Velvet Notes', '5:55 PM'),
          ('Soft Moon', '5:52 PM'),
          ('Hollow Road', '5:48 PM'),
        ].indexed) {
          final lines = _trackLines(tester, index);
          final top = tracks.dy + 52 * index;
          expect(lines[title]!.left, _near(68));
          expect(lines[title]!.top, _near(top + 43));
          expect(lines['Mira Velde  ·  $played']?.top, _near(top + 64));
        }
        expect(playedRowOf(.tracks, 'track 6'), findsNothing);
      },
    );
  });
}

/// The lines of the track at [index] by their text.
Map<String, Rect> _trackLines(WidgetTester tester, int index) => {
  for (final line in linesInWindow(
    tester,
    playedRowOf(.tracks, 'track ${index + 1}'),
  ))
    line.text: line.rect,
};

void _expectWideTracks(WidgetTester tester, Offset heading) {
  for (final (index, (title, played)) in const [
    ('Night Drive', 'Playing'),
    ('Salt Line', '5:59 PM'),
    ('Velvet Notes', '5:55 PM'),
    ('Soft Moon', '5:52 PM'),
    ('Hollow Road', '5:48 PM'),
    ('Second Sky', '5:43 PM'),
    ('Amber Garden', '5:38 PM'),
    ('Distant Tide', '5:35 PM'),
  ].indexed) {
    final lines = _trackLines(tester, index);
    expect(lines[title]!.left, _near(102), reason: title);
    expect(lines[title]!.top, _near(heading.dy + 43 + 52 * index));
    // The buttons of the hovered one leave less room for its words.
    if (index == 2) continue;
    expect(
      lines['Mira Velde  ·  Salt and Signal']?.top,
      _near(heading.dy + 64 + 52 * index),
      reason: title,
    );
    expect(lines, contains(played));
    // The bars that move stand after the word of the one that plays.
    if (index != 0) expect(lines[played]!.right, _near(628), reason: title);
  }
}

void _wideTests() {
  testWidgets('the page stands in a wide window as the approved one, with the '
      'buttons of the hovered track', (tester) async {
    await drawPlayed(
      tester,
      _page,
      name: 'overview',
      windows: const [wideWindow],
      prepare: (_) => hoverPlayed(tester, .tracks, 'track 3'),
      expectDrawn: (_) {
        expectButtonsAt(tester, const {
          'Back': Rect.fromLTWH(40, 72, 103.6, 44),
        });
        expectTextsAt(tester, const {'RECENTLY PLAYED': Offset(165.6, 65.5)});

        final tracks = _headingOf(tester, 'TRACKS');
        expect(tracks.dx, _near(50));
        _expectWideTracks(tester, tracks);
        final row = playedRowOf(.tracks, 'track 3');
        final buttons = {
          for (final (:name, :rect) in targetsOf(tester, row))
            name: rect.shift(tester.getTopLeft(row)),
        };
        for (final (name, left, width) in const [
          ('button Play next', 409.6, 114.6),
          ('button + Queue', 532.2, 95.8),
          ('button More', 636.0, 64.0),
        ]) {
          expect(buttons[name]!.left, _near(left), reason: name);
          expect(buttons[name]!.width, _near(width), reason: name);
        }

        final artists = _headingOf(tester, 'ARTISTS');
        expect(artists.dx, _near(746));
        expect(artists.dy, _near(tracks.dy));
        final albums = _headingOf(tester, 'ALBUMS');
        expect(albums.dy - artists.dy, _near(150));
        final singles = _headingOf(tester, 'SINGLES');
        expect(singles.dy - albums.dy, _near(172));
        for (var index = 0; index < 5; index++) {
          _expectTile(
            tester,
            .artists,
            '${index + 1}',
            heading: artists,
            cover: Offset(17.2 + 94.4 * index, 38),
            size: 56,
            title: 104,
          );
          for (final (kind, id, heading) in [
            (MediaKind.albums, ['1', '23', '22', '21', '20'][index], albums),
            (MediaKind.singles, 'single ${index + 1}', singles),
          ]) {
            _expectTile(
              tester,
              kind,
              id,
              heading: heading,
              cover: Offset(-2 + 94.4 * index, 40),
              size: 84,
              title: 136,
            );
          }
        }
      },
    );
  });
}

void _besideQueueTests() {
  testWidgets('beside the docked queue four artists, three albums and three '
      'singles stand on their lines, as large as drawn', (tester) async {
    await drawPlayed(
      tester,
      _page,
      name: 'beside_queue',
      windows: const [wideWindow],
      isQueueOpen: true,
      expectDrawn: (_) {
        final tracks = _headingOf(tester, 'TRACKS');
        expect(tracks.dx, _near(50));
        final artists = _headingOf(tester, 'ARTISTS');
        expect(artists.dx, _near(507.6));
        expect(artists.dy, _near(tracks.dy));
        for (var index = 0; index < 4; index++) {
          _expectTile(
            tester,
            .artists,
            '${index + 1}',
            heading: artists,
            cover: Offset(8.8 + 77.6 * index, 38),
            size: 56,
            title: 104,
          );
        }
        expect(playedRowOf(.artists, '5'), findsNothing);

        final albums = _headingOf(tester, 'ALBUMS');
        expect(albums.dy - artists.dy, _near(150));
        final singles = _headingOf(tester, 'SINGLES');
        expect(singles.dy - albums.dy, _near(172));
        for (final (kind, ids, heading) in [
          (MediaKind.albums, const ['1', '23', '22'], albums),
          (
            MediaKind.singles,
            const ['single 1', 'single 2', 'single 3'],
            singles,
          ),
        ]) {
          for (final (index, id) in ids.indexed) {
            _expectTile(
              tester,
              kind,
              id,
              heading: heading,
              cover: Offset(-2 + 103.5 * index, 40),
              size: 76,
              title: 128,
            );
          }
        }
        expect(playedRowOf(.albums, '21'), findsNothing);
        expect(playedRowOf(.singles, 'single 4'), findsNothing);
      },
    );
  });
}

void _hoveredTests() {
  for (final (kind, id, name) in const [
    (MediaKind.artists, '2', 'hovered_artist'),
    (MediaKind.albums, '22', 'hovered_album'),
  ]) {
    testWidgets('one of the ${kind.name} under the pointer has Play next and '
        '+ Queue, and nothing else moves', (tester) async {
      late List<Rect> before;
      List<Rect> covers() => [
        for (final cover in find.byType(ItemCover).evaluate())
          tester.getRect(find.byWidget(cover.widget)),
      ];
      await drawPlayed(
        tester,
        _page,
        name: name,
        windows: const [wideWindow],
        prepare: (_) async {
          before = covers();
          await hoverPlayed(tester, kind, id);
        },
        expectDrawn: (_) {
          for (final label in ['Play next', '+ Queue']) {
            expect(
              inPlayedRow(kind, id, find.bySemanticsLabel(label)),
              findsWidgets,
            );
          }
          expect(covers(), before);
        },
      );
    });
  }
}

void _fullListTests() {
  for (final (kind, windows) in const [
    (MediaKind.artists, [wideWindow]),
    (MediaKind.albums, [compactWindow, wideWindow]),
    (MediaKind.singles, [compactWindow]),
    (MediaKind.tracks, [compactWindow, wideWindow]),
  ]) {
    testWidgets('all ${kind.name} stand below Play and Shuffle with what is '
        'known of their plays', (tester) async {
      final rows = approvedRows(kind);
      await drawPlayed(
        tester,
        playedState([playedList(kind, rows: rows)]),
        place: fullListOf(kind),
        name: 'all_${kind.name}',
        windows: windows,
        expectDrawn: (window) {
          final play = tester.getRect(find.byType(PlayShuffleRow));
          final first = tester.getRect(playedRowOf(kind, rows.first.item.id));
          expect(first.top, greaterThanOrEqualTo(play.bottom));

          final spoken = _spoken(tester);
          for (final said in switch (kind) {
            .artists => ['Mira Velde, 9 plays', 'Tessel Grey, 1 play'],
            .albums => ['Salt and Signal, Mira Velde', 'Two Lamps'],
            .singles => ['Tin Lantern', '5:31 PM', 'yesterday'],
            .tracks => ['Night Drive', 'Playing', '5:59 PM', 'yesterday'],
          }) {
            expect(spoken, contains(said));
          }
          if (kind == .albums && window == wideWindow) {
            final cover = find.byType(ItemCover);
            final [one, two] = [
              for (final id in ['1', '23'])
                tester.getRect(inPlayedRow(kind, id, cover)),
            ];
            expect(one.width, closeTo(140, 0.1));
            expect(two.left - one.left, _near(163));
          }
        },
      );
    });
  }
}

const _failed = ErrorStatus(
  message: recentlyPlayedLoadFailedMessage,
  canRetry: true,
);

void _statusTests() {
  for (final (name, status, isDownloadedOnly, window, says) in const [
    ('loading', LoadingStatus(), false, compactWindow, 'Loading'),
    (
      'empty',
      EmptyStatus(message: noRecentlyPlayedMessage),
      false,
      compactWindow,
      noRecentlyPlayedMessage,
    ),
    (
      'empty_downloaded',
      EmptyStatus(message: noDownloadedRecentsMessage),
      true,
      wideWindow,
      noDownloadedRecentsMessage,
    ),
    ('failed', _failed, false, compactWindow, recentlyPlayedLoadFailedMessage),
  ]) {
    testWidgets('the page without rows is drawn: $name', (tester) async {
      await drawPlayed(
        tester,
        withoutRows(overview, status, isDownloadedOnly: isDownloadedOnly),
        name: name,
        windows: [window],
        expectDrawn: (_) {
          expect(_spoken(tester), contains(says));
          expect(linesReading(tester, 'ARTISTS'), isEmpty);
          expect(spokenPart('Downloaded'), findsOneWidget);
        },
      );
    });
  }
}

void _listEndTests() {
  for (final (name, status, says) in const [
    ('more_loading', LoadingStatus(), 'Loading more'),
    (
      'more_failed',
      ErrorStatus(message: recentlyPlayedRowsFailedMessage, canRetry: true),
      recentlyPlayedRowsFailedMessage,
    ),
  ]) {
    testWidgets('the end of all tracks is drawn: $name', (tester) async {
      await drawPlayed(
        tester,
        playedState([
          playedList(.tracks, rows: approvedTracks, moreStatus: status),
        ]),
        place: fullListOf(.tracks),
        name: name,
        windows: const [compactWindow],
        prepare: (_) => scrollPlayedToEnd(tester),
        expectDrawn: (_) => expect(_spoken(tester), contains(says)),
      );
    });
  }
}

void _mixedTests() {
  testWidgets('offline, with a list without rows and one that could not be '
      'read, each says so in its place', (tester) async {
    const reason = 'Nothing here plays offline.';
    await drawPlayed(
      tester,
      playedState(
        approvedLists([
          playedList(
            .artists,
            status: const EmptyStatus(message: noDownloadedRecentsMessage),
          ),
          playedList(.albums, status: _failed),
        ]),
        isDownloadedOnly: true,
        canPlay: false,
        playOffReason: reason,
        canRefresh: false,
      ),
      name: 'lists_without_rows',
      windows: const [compactWindow],
      isOffline: true,
      expectDrawn: (_) {
        for (final says in [
          reason,
          noDownloadedRecentsMessage,
          recentlyPlayedLoadFailedMessage,
        ]) {
          expect(_spoken(tester), contains(says));
        }
      },
    );
  });
}

void _largeTextTests() {
  testWidgets('with text at 130% the page on a phone has all its sections', (
    tester,
  ) async {
    await drawPlayed(
      tester,
      _page,
      name: 'overview',
      windows: const [compactWindow],
      textScale: 1.3,
      expectDrawn: (_) {
        expect(linesReading(tester, 'ARTISTS'), hasLength(1));
        expect(spokenPart('See all artists'), findsOneWidget);
      },
    );
  });
}

void _sectionTests() {
  testWidgets('the section on Home is one line of covers without a play '
      'button', (tester) async {
    await drawPlayedOnHome(
      tester,
      expectDrawn: (window) {
        final (left, step, size, count) = window == compactWindow
            ? (22.0, 180.0, 166.0, 2)
            : (66.0, 164.0, 118.0, 5);
        final covers = [
          for (final row in approvedAlbums.take(count))
            tester.getRect(
              inPlayedRow(.albums, row.item.id, find.byType(ItemCover)),
            ),
        ];
        for (final (index, cover) in covers.indexed) {
          expect(cover.left, _near(left + step * index));
          expect(cover.width, _near(size));
          expect(cover.top, covers.first.top);
        }
        if (window == wideWindow) {
          for (final (id, line) in const [
            ('1', 'Salt and Signal'),
            ('21', 'The Quiet Engines'),
          ]) {
            expect(
              linesInWindow(
                tester,
                playedRowOf(.albums, id),
              ).map((line) => line.text),
              contains(line),
            );
          }
        }
        expect(
          inPlayedRow(.albums, '1', find.bySemanticsLabel(RegExp('^Play '))),
          findsNothing,
        );
      },
    );
  });
}
