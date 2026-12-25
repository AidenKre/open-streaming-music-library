import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/recently_added/view/recently_added_words.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/media_kind.dart';

import 'recently_added_page_stage.dart';

void main() {
  _lineTests();
}

void _lineTests() {
  test('the line below the title has the number of the list and its order, on '
      'All the number of the albums', () {
    expect(addedState().line, '23 albums · newest first');
    expect(addedState(count: null).line, 'newest first');
    for (final (kind, sort, line) in <(MediaKind, LibrarySort, String)>[
      (.artists, .dateAdded, '1 artist · newest first'),
      (.artists, .title, '1 artist · by name'),
      (.albums, .title, '1 album · by title'),
      (.singles, .artist, '1 single · by artist'),
      (.tracks, .year, '1 track · oldest first'),
    ]) {
      expect(
        addedState(content: listOf(kind, sort: sort), count: 1).line,
        line,
      );
    }
  });
}
