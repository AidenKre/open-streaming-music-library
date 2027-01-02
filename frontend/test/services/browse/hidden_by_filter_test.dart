// Whether the Downloaded filter is why a list has no rows.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/browse/library_rows.dart';
import 'package:riverpod/riverpod.dart';

import '../../helpers/run_async_until.dart';
import '../../helpers/test_container.dart';

final _isHidden = Provider.autoDispose.family<bool?, ListQuery>(
  watchIsHiddenByFilter,
);

final _asked = ListQuery(
  kind: MediaKind.albums,
  artistId: 7,
  searchText: 'moth',
  filter: LibraryFilter.downloaded,
);

/// What the list of [_asked] has without its filter. Every other list is empty.
ProviderContainer _container(Stream<int> Function() count) => testContainer(
  overrides: [
    listCountProvider.overrideWith(
      (ref, query) =>
          query ==
              ListQuery(kind: MediaKind.albums, artistId: 7, searchText: 'moth')
          ? count()
          : Stream.value(0),
    ),
  ],
);

void main() {
  _numberTests();
  _otherFilterTest();
  _albumTest();
}

void _numberTests() {
  for (final (name, count, expected)
      in <(String, Stream<int> Function(), bool)>[
        ('has rows without it', () => Stream.value(2), true),
        ('has none without it either', () => Stream.value(0), false),
        ('cannot be counted', () => Stream.error(Exception('no disk')), false),
      ]) {
    test('a list that $name is told apart once that is read', () async {
      final answer = Completer<void>();
      final container = _container(
        () => Stream.fromFuture(answer.future).asyncExpand((_) => count()),
      );
      final heard = container.listen(_isHidden(_asked), (_, _) {});
      expect(heard.read(), isNull);

      answer.complete();
      await turnsUntil(() => heard.read() != null, reason: 'the number');
      expect(heard.read(), expected);
    });
  }
}

void _otherFilterTest() {
  test('without the Downloaded filter nothing is hidden by it, and no number '
      'is waited for', () {
    final container = _container(() => Stream.value(2));
    for (final filter in [
      LibraryFilter.all,
      LibraryFilter.notOnDevice,
      LibraryFilter.flacOnly,
    ]) {
      final query = ListQuery(
        kind: MediaKind.albums,
        artistId: 7,
        searchText: 'moth',
        filter: filter,
      );
      expect(container.read(_isHidden(query)), isFalse, reason: filter.name);
    }
  });
}

void _albumTest() {
  test('the list of an album is told from the tracks of that album', () async {
    const album = AlbumScope(artistId: 7, albumId: 9);
    final every = ListQuery.album(album).unordered;
    final container = testContainer(
      overrides: [
        listCountProvider.overrideWith(
          (ref, query) => Stream.value(query == every ? 2 : 0),
        ),
      ],
    );
    final heard = container.listen(
      _isHidden(ListQuery.album(album, filter: LibraryFilter.downloaded)),
      (_, _) {},
    );
    await turnsUntil(() => heard.read() != null, reason: 'the number');
    expect(heard.read(), isTrue);
  });
}
