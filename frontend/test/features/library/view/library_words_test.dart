import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/library/view/library_words.dart';
import 'package:frontend/models/media_kind.dart';

import 'library_page_stage.dart';

void main() {
  _tabWordTests();
  _countTests();
  _factTests();
}

void _tabWordTests() {
  test('each list has its own name, on its tab and in the search field', () {
    expect(
      {for (final tab in MediaKind.values) tab: (tab.tabLabel, tab.searchHint)},
      {
        MediaKind.artists: ('Artists', 'Search artists'),
        MediaKind.albums: ('Albums', 'Search albums'),
        MediaKind.singles: ('Singles', 'Search singles'),
        MediaKind.tracks: ('Tracks', 'Search tracks'),
      },
    );
  });
}

void _countTests() {
  test('a number has its word in the singular for one only, and a comma '
      'between its thousands', () {
    expect(
      [
        MediaKind.artists.countLine(1204),
        MediaKind.artists.countLine(1),
        MediaKind.albums.countLine(1),
        MediaKind.albums.countLine(0),
        MediaKind.singles.countLine(1),
        MediaKind.singles.countLine(7),
        MediaKind.tracks.countLine(1),
        MediaKind.tracks.countLine(48213),
      ],
      [
        '1,204 artists',
        '1 artist',
        '1 album',
        '0 albums',
        '1 single',
        '7 singles',
        '1 track',
        '48,213 tracks',
      ],
    );
  });

  test('the line of all numbers is in the order of the tabs and leaves out '
      'what is not known, which is not none', () {
    for (final (counts, line) in [
      (approvedCounts, '6 artists · 23 albums · 7 singles · 219 tracks'),
      (
        const {MediaKind.tracks: 219, MediaKind.artists: 6},
        '6 artists · 219 tracks',
      ),
      (noCounts, '0 artists · 0 albums · 0 singles · 0 tracks'),
      (const <MediaKind, int>{}, null),
    ]) {
      expect(libraryState(counts: counts).allCountsLine, line);
    }
  });

  test('the number of the shown tab is its own, or nothing while it is not '
      'known', () {
    expect(libraryState(tab: .albums).shownCountLine, '23 albums');
    expect(libraryState(tab: .tracks).shownCountLine, '219 tracks');
    expect(
      libraryState(
        tab: .albums,
        counts: const {MediaKind.artists: 6},
      ).shownCountLine,
      isNull,
    );
  });
}

void _factTests() {
  test('what an artist has is said in the lines of a row and of a card, '
      'without what is not known and what they have none of', () {
    for (final (facts, row, card) in [
      (
        // 201.9 minutes.
        factsOf(albums: 5, singles: 7, tracks: 56, seconds: 12114),
        ['5 albums · 7 singles', '56 tracks · 202 min'],
        ['5 albums · 7 singles · 56 tracks', '202 min'],
      ),
      (
        factsOf(albums: 1, tracks: 1204, seconds: 60),
        ['1 album', '1,204 tracks · 1 min'],
        ['1 album · 1,204 tracks', '1 min'],
      ),
      (
        factsOf(albums: 0, singles: 1, tracks: 1, seconds: 59.9),
        ['1 single', '1 track · Under 1 min'],
        ['1 single · 1 track', 'Under 1 min'],
      ),
      (
        factsOf(albums: 2, tracks: 9, seconds: null),
        ['2 albums', '9 tracks'],
        ['2 albums · 9 tracks'],
      ),
      (
        factsOf(albums: 0, tracks: 3, seconds: 700),
        ['3 tracks · 12 min'],
        ['3 tracks', '12 min'],
      ),
    ]) {
      expect(facts.rowLines, row);
      expect(facts.cardLines, card);
    }
  });
}
