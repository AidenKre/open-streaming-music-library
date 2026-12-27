import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/artist/artist_viewmodel.dart';
import 'package:frontend/features/artist/view/artist_words.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/library_sort.dart';

import 'artist_page_stage.dart';

void main() {
  _totalsTests();
  _lineTests();
  _orderTests();
}

void _totalsTests() {
  test('the totals name every section, also an empty one, and leave out a '
      'length that is not known or of nothing', () {
    expect(artistHeader().totals, [
      '5 albums',
      '7 singles',
      '56 tracks',
      '202 min',
    ]);
    expect(
      artistHeader(albums: 0, singles: 1, tracks: 1, seconds: null).totals,
      ['0 albums', '1 single', '1 track'],
    );
    expect(artistHeader(albums: 0, singles: 0, tracks: 0, seconds: 0).totals, [
      '0 albums',
      '0 singles',
      '0 tracks',
    ]);
    const unread = ArtistHeader(name: 'Ann', coverArtId: null, facts: null);
    expect(unread.totals, isEmpty);
  });
}

void _lineTests() {
  final header = artistHeader(singles: 2);

  test('the line of a full list says how much it holds and its order', () {
    String? line(ArtistSection section, {bool isWide = true}) =>
        header.lineOf(fullList(section), isWide: isWide);
    // Of the 56 tracks 2 are singles, of 3:07 each.
    expect(line(.albums), '5 albums · 54 tracks · oldest first');
    expect(
      line(.singles),
      '2 singles · 6 min · tracks with no album · oldest first',
    );
    expect(
      line(.singles, isWide: false),
      '2 singles · 6 min · no album · oldest first',
    );
    expect(line(.tracks), '56 tracks · 202 min · album by album');
  });

  test('the length of the singles is left out while a row or a length is '
      'missing', () {
    for (final list in [
      fullList(.singles, moreStatus: const LoadingStatus()),
      fullList(
        .singles,
        rows: [trackRow('a', 'Hail'), trackRow('b', 'Ivy', length: null)],
      ),
    ]) {
      expect(
        header.lineOf(list, isWide: false),
        '2 singles · no album · oldest first',
      );
    }
  });
}

void _orderTests() {
  test('every order that a full list offers is named in its line', () {
    final ends = {
      for (final section in ArtistSection.values)
        for (final (:sort, label: _) in section.sorts)
          sort: artistHeader()
              .lineOf(fullList(section, sort: sort), isWide: true)!
              .split(' · ')
              .last,
    };
    expect(ends, {
      LibrarySort.year: 'oldest first',
      LibrarySort.title: 'by title',
      LibrarySort.dateAdded: 'recently added first',
      LibrarySort.album: 'album by album',
    });
  });
}
