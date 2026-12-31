import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/artist/artist_viewmodel.dart';
import 'package:frontend/features/artist/view/single_card.dart';
import 'package:frontend/features/artist/view/singles_shelf.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/ui/common/crossed_cover_place.dart';
import 'package:frontend/ui/design/slab.dart';
import 'package:frontend/ui/design/tape.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/mouse.dart';
import '../../../helpers/typed_parts.dart';
import '../../../ui/design/print_piece.dart' show targetsOf;
import '../fake_artist_commands.dart';
import 'artist_page_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _headButtonTests();
  _syncTests();
  _runningSyncTests();
  _sectionTests();
  _emptyTests();
  _nothingTests();
  _albumPressTests();
  _heardAlbumTests();
  _albumLineTests();
  _offlineTests();
  _tapeTests();
  _hoveredAlbumTests();
  _trackTests();
  _shelfTests();
}

const _windows = [compactWindow, wideWindow];

/// The content of the page on the overview and in a full list, by what its Play
/// and Shuffle are for.
final _contents = {'artist': overviewOf(), 'tracks': fullList(.tracks)};

/// What the page sent, without its requests for more rows.
List<String> _sent(List<String> calls) => [
  for (final call in calls)
    if (call != 'load more') call,
];

void _headButtonTests() {
  for (final window in _windows) {
    testWidgets('Play, Shuffle and Refresh ask for what they say, and Refresh '
        'is off when the state says so, ${window.width} wide', (tester) async {
      for (final MapEntry(key: what, value: content) in _contents.entries) {
        final names = ['Play $what', 'Shuffle $what', 'Refresh'];
        final on = await showArtist(
          tester,
          artistState(content: content),
          window: window,
        );
        for (final name in names) {
          await pressOnPage(tester, name);
        }
        expect(_sent(on.calls), ['play', 'shuffle', 'refresh']);

        final off = await showArtist(
          tester,
          artistState(content: content, isOffline: true, canPlay: false),
          window: window,
        );
        for (final name in names) {
          await pressOnPage(tester, name);
        }
        expect(_sent(off.calls), isEmpty);
      }
    });
  }
}

void _syncTests() {
  for (final window in _windows) {
    testWidgets('a failed sync stands above all rows, and its button syncs '
        'again, ${window.width} wide', (tester) async {
      for (final content in _contents.values) {
        final commands = await showArtist(
          tester,
          artistState(content: content, syncLine: const SyncFailedLine()),
          window: window,
        );
        final [tryAgain] = buttonsOfPage(tester, 'Try again');
        final row = tester.getRect(artistRowOf(.tracks, 't2'));
        expect(tryAgain.bottom, lessThanOrEqualTo(row.top));

        await pressOnPage(tester, 'Try again');
        expect(_sent(commands.calls), ['refresh']);
      }
    });
  }
}

void _runningSyncTests() {
  testWidgets('a sync that runs moves no row, and Refresh takes no second '
      'press until the one it asked for is over', (tester) async {
    for (final (window, content) in [
      for (final window in _windows)
        for (final content in _contents.values) (window, content),
    ]) {
      Future<(FakeArtistCommands, Rect)> show(SyncLine line) async => (
        await showArtist(
          tester,
          artistState(content: content, syncLine: line),
          window: window,
        ),
        tester.getRect(artistRowOf(.tracks, 't2')),
      );
      final (_, atRest) = await show(const NoSyncLine());
      final (commands, whileRunning) = await show(const SyncingLine());
      expect(whileRunning, atRest);

      final gate = commands.refreshGate = Completer();
      await pressOnPage(tester, 'Refresh');
      await pressOnPage(tester, 'Refresh');
      expect(_sent(commands.calls), ['refresh']);
      gate.complete();
      await tester.pumpAndSettle();
      await pressOnPage(tester, 'Refresh');
      expect(_sent(commands.calls), ['refresh', 'refresh']);
    }
  });
}

void _sectionTests() {
  testWidgets('each heading has its number and opens the full list of its '
      'section', (tester) async {
    for (final window in _windows) {
      final commands = await showArtist(tester, artistState(), window: window);
      for (final name in [
        'See all 5 albums',
        'See all 7 singles',
        'See all 56 tracks',
      ]) {
        final [heading] = buttonsOfPage(tester, name);
        expect(heading.height, closeTo(44, 0.1));
        await pressOnPage(tester, name);
      }
      expect(commands.calls, [
        'section albums',
        'section singles',
        'section tracks',
      ]);
    }
  });

  testWidgets('a heading over one item speaks of one', (tester) async {
    await showArtist(
      tester,
      artistState(header: artistHeader(albums: 1, singles: 1, tracks: 1)),
      window: compactWindow,
    );
    for (final name in [
      'See all 1 album',
      'See all 1 single',
      'See all 1 track',
    ]) {
      expect(buttonsOfPage(tester, name), hasLength(1), reason: name);
    }
  });

  testWidgets('a track and a single by another artist than the one of the page '
      'name that artist, the others none', (tester) async {
    const guest = 'Guest Singer';
    for (final window in _windows) {
      await showArtist(
        tester,
        artistState(
          content: overviewOf(
            singles: [
              trackRow('s2', 'Hail', artist: guest),
              twoSingles[1],
            ],
            tracks: [
              trackRow('t2', 'Moss', artist: guest, album: 'Air'),
              twoTracks[1],
            ],
          ),
        ),
        window: window,
      );
      expect(
        find.bySemanticsLabel(RegExp('^(Hail|Moss).*$guest')),
        findsExactly(2),
      );
      expect(find.bySemanticsLabel(RegExp('Mira Velde,|, Mira')), findsNothing);
      expect(find.textContaining(guest), findsExactly(2));
    }
  });

  testWidgets('a number that is not known is left out of its heading', (
    tester,
  ) async {
    const unread = ArtistHeader(name: 'Ann', coverArtId: null, facts: null);
    final commands = await showArtist(
      tester,
      artistState(header: unread),
      window: compactWindow,
    );
    await pressOnPage(tester, 'See all albums');
    expect(commands.calls, ['section albums']);
    expect(wordsOfPage(tester), isNot(contains('0')));
  });
}

/// Every line that a page without rows may have.
const _emptyWords = {
  'No albums',
  'Tracks with no album tag are under Singles.',
  'Its tracks have no album tag.',
  'No singles',
  'Every track of Mira Velde is on an album.',
  'Every track is on an album.',
  'No tracks',
  'Nothing by Mira Velde is in the library.',
};

List<String> _emptyLines(WidgetTester tester) => [
  for (final line in wordsOfPage(tester))
    if (_emptyWords.contains(line)) line,
];

void _emptyTests() {
  testWidgets('an empty section says where the tracks are, and only when there '
      'are some', (tester) async {
    for (final (window, content, lines) in [
      (
        compactWindow,
        overviewOf(albums: []),
        ['No albums', 'Its tracks have no album tag.'],
      ),
      (
        wideWindow,
        overviewOf(albums: []),
        ['No albums', 'Tracks with no album tag are under Singles.'],
      ),
      (
        compactWindow,
        overviewOf(singles: []),
        ['No singles', 'Every track is on an album.'],
      ),
      (
        wideWindow,
        overviewOf(singles: []),
        ['No singles', 'Every track of Mira Velde is on an album.'],
      ),
      (
        wideWindow,
        overviewOf(albums: [], singles: []),
        ['No albums', 'No singles'],
      ),
    ]) {
      await showArtist(tester, artistState(content: content), window: window);
      expect(_emptyLines(tester), lines);
    }
  });
}

void _nothingTests() {
  testWidgets('an artist with nothing at all has three short lines, and only '
      'on a wide page and under No tracks the one that names them', (
    tester,
  ) async {
    final nothing = artistState(
      header: artistHeader(albums: 0, singles: 0, tracks: 0, seconds: 0),
      content: overviewOf(albums: [], singles: [], tracks: []),
      canPlay: false,
    );
    await showArtist(tester, nothing, window: compactWindow);
    expect(_emptyLines(tester), ['No albums', 'No singles', 'No tracks']);

    await showArtist(tester, nothing, window: wideWindow);
    expect(_emptyLines(tester), [
      'No tracks',
      'Nothing by Mira Velde is in the library.',
      'No albums',
      'No singles',
    ]);
    final [noTracks] = linesOfPage(tester, 'No tracks');
    final [nothingBy] = linesOfPage(
      tester,
      'Nothing by Mira Velde is in the library.',
    );
    expect(nothingBy.left, closeTo(noTracks.left, 0.1));
    expect(
      nothingBy.top,
      inInclusiveRange(noTracks.top + 1, noTracks.top + 30),
    );
    expect(find.bySemanticsLabel(RegExp('See all')), findsNothing);
  });
}

void _albumPressTests() {
  for (final window in _windows) {
    testWidgets('the play button of a cover plays that album and does not open '
        'it, and the cover opens it, ${window.width} wide', (tester) async {
      for (final content in [overviewOf(), fullList(.albums)]) {
        final commands = await showArtist(
          tester,
          artistState(content: content),
          window: window,
        );
        final [play] = buttonsOfPage(tester, 'Play Birch');
        expect(play.shortestSide, greaterThanOrEqualTo(44));
        await pressOnPage(tester, 'Play Birch');
        expect(_sent(commands.calls), ['play album a']);

        final card = tester.getRect(artistRowOf(.albums, 'a'));
        await tester.tapAt(card.topLeft + const Offset(24, 24));
        expect(_sent(commands.calls), ['play album a', 'album a']);
      }
    });
  }

  testWidgets('a single has no play button', (tester) async {
    for (final window in _windows) {
      await showArtist(tester, artistState(), window: window);
      expect(artistRowOf(.singles, 's2'), findsOneWidget);
      expect(find.bySemanticsLabel('Play Hail'), findsNothing);
    }
  });
}

void _heardAlbumTests() {
  testWidgets('the cover of the album that is heard has Pause in the place of '
      'Play, and Play again while it is paused', (tester) async {
    final albums = [
      albumRow('b', 'Air', isPlaying: true),
      albumRow('a', 'Oak'),
    ];
    for (final window in _windows) {
      for (final content in [
        overviewOf(albums: albums),
        fullList(.albums, rows: albums),
      ]) {
        final heard = await showArtist(
          tester,
          artistState(content: content, isPlaybackOn: true),
          window: window,
        );
        expect(buttonsOfPage(tester, 'Play Air'), isEmpty);
        await pressOnPage(tester, 'Pause Air');
        await pressOnPage(tester, 'Play Oak');
        expect(_sent(heard.calls), ['pause album b', 'play album a']);

        final paused = await showArtist(
          tester,
          artistState(content: content),
          window: window,
        );
        expect(buttonsOfPage(tester, 'Pause Air'), isEmpty);
        await pressOnPage(tester, 'Play Air');
        expect(_sent(paused.calls), ['play album b']);
      }
    }
  });
}

void _albumLineTests() {
  testWidgets('the line below an album is never cut: it has the number of '
      'tracks, or that the album is downloaded', (tester) async {
    final albums = [
      albumRow('b', 'Air', year: 2019, tracks: 11),
      albumRow('a', 'Oak', year: 2020, tracks: 11, isSaved: true),
    ];
    for (final (window, content) in [
      (wideWindow, overviewOf(albums: albums)),
      (wideWindow, fullList(.albums, rows: albums)),
      (compactWindow, fullList(.albums, rows: albums)),
    ]) {
      await showArtist(tester, artistState(content: content), window: window);
      final words = wordsOfPage(tester).join(' ');
      expect(words, contains('2019 · 11 tracks'));
      expect(words, matches(RegExp('2020 +· +(Downloaded|Saved)')));
      expect(words, isNot(contains('…')));
    }
  });
}

void _offlineTests() {
  testWidgets('offline an empty section says nothing of what the library has', (
    tester,
  ) async {
    for (final window in _windows) {
      for (final (content, lines) in [
        (overviewOf(albums: []), ['No albums']),
        (overviewOf(singles: []), ['No singles']),
        (overviewOf(tracks: []), ['No tracks']),
      ]) {
        await showArtist(
          tester,
          artistState(content: content, isOffline: true),
          window: window,
        );
        expect(_emptyLines(tester), lines);
      }
    }
  });
}

void _tapeTests() {
  testWidgets('no tape holds the cover of a single or the place of a cover '
      'that is not there', (tester) async {
    for (final window in _windows) {
      await showArtist(
        tester,
        artistState(content: overviewOf(albums: [])),
        window: window,
      );
      for (final kind in [SingleCard, CrossedCoverPlace]) {
        final part = find.byType(kind);
        expect(part, findsWidgets);
        expect(
          find.descendant(of: part, matching: find.byType(Tape)),
          findsNothing,
        );
      }
    }
  });
}

void _hoveredAlbumTests() {
  testWidgets('a hovered album of a wide page has Play next, + Queue and its '
      'play button side by side, none over another', (tester) async {
    for (final content in [overviewOf(), fullList(.albums)]) {
      final commands = await showArtist(
        tester,
        artistState(content: content),
        window: wideWindow,
      );
      final card = artistRowOf(.albums, 'b');
      Map<String, Rect> buttons() => {
        for (final (:name, :rect) in targetsOf(tester, card))
          if (name.startsWith('button')) name: rect,
      };
      expect(buttons().keys, ['button Play Air']);

      final mouse = await mouseAt(tester, tester.getCenter(card));
      await tester.pump();
      final shown = buttons();
      expect(
        shown.keys,
        containsAll(['button Play Air', 'button Play next', 'button + Queue']),
      );
      final places = shown.values.toList();
      for (final (index, place) in places.indexed) {
        for (final other in places.skip(index + 1)) {
          expect(place.deflate(0.1).overlaps(other), isFalse);
        }
      }

      final page = tester.getTopLeft(card);
      await tester.tapAt(page + shown['button Play next']!.center);
      await tester.tapAt(page + shown['button + Queue']!.center);
      expect(_sent(commands.calls), [
        'row action b playNext',
        'row action b addToQueue',
      ]);
      await mouse.removePointer();
    }
  });
}

void _trackTests() {
  testWidgets('a track plays in the section where it is pressed, and its menu '
      'opens at a long press', (tester) async {
    // A single stands in both sections.
    final both = trackRow('s', 'Hail');
    for (final window in _windows) {
      final commands = await showArtist(
        tester,
        artistState(
          content: overviewOf(singles: [both], tracks: [...twoTracks, both]),
        ),
        window: window,
      );
      for (final section in [ArtistSection.singles, ArtistSection.tracks]) {
        final row = artistRowOf(section, 's');
        final left = tester.getRect(row).centerLeft + const Offset(20, 0);
        await tester.tapAt(left);
        await tester.longPressAt(left);
      }
      expect(commands.calls, [
        'tap singles s',
        'long press s',
        'tap tracks s',
        'long press s',
      ]);
    }
  });

  testWidgets('a track without an album is called a single, one that has it '
      'names that', (tester) async {
    await showArtist(
      tester,
      artistState(
        content: overviewOf(
          tracks: [
            trackRow('a', 'Moss', album: 'Air'),
            trackRow('b', 'Hail', album: ' '),
          ],
        ),
      ),
      window: compactWindow,
    );
    expect(
      spokenLabels(tester),
      containsAll(['Moss, Air, 3:07', 'Hail, Single, 3:07']),
    );
  });
}

void _shelfTests() {
  testWidgets('the button at the end of the singles brings the next ones until '
      'the last is there', (tester) async {
    await showArtist(
      tester,
      artistState(
        content: overviewOf(
          singles: [
            for (final id in ['d', 'c', 'b', 'a']) trackRow(id, 'Single $id'),
          ],
        ),
      ),
      window: compactWindow,
    );
    final chip = tester.widget<Slab>(
      find.descendant(
        of: find.byType(SinglesShelf),
        matching: find.byType(Slab),
      ),
    );
    expect(chip.ink, SlabInk.plain, reason: 'it has no second print');
    final last = artistRowOf(.singles, 'a');
    expect(tester.getRect(last).left, greaterThan(compactWindow.width));

    var presses = 0;
    while (buttonsOfPage(tester, 'More singles').isNotEmpty) {
      await pressOnPage(tester, 'More singles');
      await tester.pumpAndSettle();
      expect(++presses, lessThan(5));
    }
    expect(tester.getRect(last).right, lessThanOrEqualTo(compactWindow.width));
  });

  testWidgets('one single that has the room has no button beside it', (
    tester,
  ) async {
    await showArtist(
      tester,
      artistState(content: overviewOf(singles: [trackRow('a', 'Hail')])),
      window: compactWindow,
    );
    expect(artistRowOf(.singles, 'a'), findsOneWidget);
    expect(buttonsOfPage(tester, 'More singles'), isEmpty);
  });
}
