import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';

void main() {
  _equalityTests();
  _orderTests();
  _unorderedTests();
}

ListQuery _query({
  MediaKind kind = MediaKind.tracks,
  int? artistId = 4,
  LibrarySort sort = LibrarySort.year,
  String searchText = 'moss',
  LibraryFilter filter = LibraryFilter.downloaded,
}) => ListQuery(
  kind: kind,
  artistId: artistId,
  sort: sort,
  searchText: searchText,
  filter: filter,
);

void _equalityTests() {
  test('two list queries are equal when every part is', () {
    expect(_query(), _query());
    expect(_query().hashCode, _query().hashCode);

    for (final other in [
      _query(kind: MediaKind.singles),
      _query(artistId: 5),
      _query(artistId: null),
      _query(sort: LibrarySort.title),
      _query(searchText: 'Moss'),
      _query(filter: LibraryFilter.all),
    ]) {
      expect(other, isNot(_query()));
    }
  });
}

void _orderTests() {
  test('only tracks are ordered by album', () {
    for (final kind in [
      MediaKind.artists,
      MediaKind.albums,
      MediaKind.singles,
    ]) {
      expect(
        () => _query(kind: kind, sort: LibrarySort.album),
        throwsArgumentError,
        reason: kind.name,
      );
    }
    expect(_query(sort: LibrarySort.album).sort, LibrarySort.album);
  });

  test('best match needs a search text that is not blank', () {
    for (final text in ['', '   ']) {
      expect(
        () => _query(sort: LibrarySort.bestMatch, searchText: text),
        throwsArgumentError,
        reason: '"$text"',
      );
    }
    expect(_query(sort: LibrarySort.bestMatch).sort, LibrarySort.bestMatch);
  });
}

void _unorderedTests() {
  test('without its order a list keeps everything that says which rows it has, '
      'and is the same from every order', () {
    expect(
      _query(sort: LibrarySort.bestMatch).unordered,
      _query(sort: LibrarySort.title),
    );
    final album = ListQuery.album(
      const AlbumScope(artistId: 4, albumId: 9),
      filter: LibraryFilter.flacOnly,
    ).onlyDownloaded;
    final unordered = album.unordered;

    expect(
      (unordered.kind, unordered.artistId, unordered.albumId, unordered.sort),
      (MediaKind.tracks, 4, 9, LibrarySort.title),
    );
    expect(unordered.filters, {
      LibraryFilter.flacOnly,
      LibraryFilter.downloaded,
    });
  });
}
