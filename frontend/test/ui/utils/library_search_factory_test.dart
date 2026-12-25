import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/item_kind.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/browse_repository.dart';
import 'package:frontend/ui/albums_page.dart';
import 'package:frontend/ui/artist_page.dart';
import 'package:frontend/ui/search_page.dart';
import 'package:frontend/ui/tracks_page.dart';
import 'package:frontend/ui/utils/library_search_controller.dart';

import '../../helpers/test_database.dart';
import '../browse_harness.dart';

/// Pages get their search controller from the factory provider; no view
/// constructs one with a repository.
void main() {
  late AppDatabase db;
  late BrowseHarness harness;
  late List<String> requests;

  setUpAll(() {});

  setUp(() async {
    db = testDatabase();
    harness = await BrowseHarness.create(db);
    addTearDown(harness.dispose);
    requests = [];
  });

  String describe(Set<ItemKind> types, int limit) =>
      '${(types.map((t) => t.name).toList()..sort()).join('+')}@$limit';

  for (final (name, page, expected) in [
    (
      'Artists root',
      const Scaffold(body: ArtistsPage(browseAll: true)),
      'artist@100',
    ),
    (
      'Tracks root',
      const Scaffold(body: TracksPage(browseAll: true)),
      'track@100',
    ),
    // The all-Albums browse searches albums only.
    (
      'Albums browse',
      const Scaffold(body: AlbumsPage(browseAll: true)),
      'album@100',
    ),
    // Global Search caps at 100 per type.
    ('global Search', const SearchPage(), 'album+artist+track@100'),
  ]) {
    testWidgets('$name asks the factory for its controller', (tester) async {
      await tester.pumpWidget(
        harness.wrap(
          page,
          overrides: [
            librarySearchControllerFactoryProvider.overrideWith(
              (ref) =>
                  ({
                    required types,
                    required limitPerType,
                    required downloadedOnly,
                  }) {
                    requests.add(describe(types, limitPerType));
                    return LibrarySearchController(
                      repository: BrowseRepository(ref.read(databaseProvider)),
                      types: types,
                      limitPerType: limitPerType,
                      downloadedOnly: downloadedOnly,
                    );
                  },
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();
      expect(requests, [expected]);
      await teardownTree(tester);
    });
  }

  test('the default factory builds a controller over the repository', () async {
    final container = ProviderContainer(
      overrides: [databaseProvider.overrideWithValue(db)],
    );
    addTearDown(container.dispose);
    final search = container.read(librarySearchControllerFactoryProvider)(
      types: {ItemKind.track},
      limitPerType: 100,
      downloadedOnly: () => false,
    );
    addTearDown(search.dispose);
    expect(search.isActive, isFalse);
    expect(search.results.tracks, isEmpty);
  });
}
