import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart' show AppDatabase;
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/library_tool.dart';
import 'package:frontend/models/downloads_usage.dart';
import 'package:frontend/models/upload_group.dart';
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/duplicates/duplicates_review.dart';
import 'package:frontend/services/duplicates/possible_duplicates_count.dart';
import 'package:frontend/services/feature_providers.dart';
import 'package:frontend/services/library_tools.dart';
import 'package:frontend/services/uploads/uploads_overview.dart';
import 'package:frontend/services/uploads/uploads_overview_provider.dart';

import '../helpers/run_async_until.dart';
import '../helpers/server_binding.dart';
import '../helpers/test_container.dart';
import '../helpers/test_database.dart';
import '../helpers/upload_groups.dart';

List<Override> _advertised({
  bool duplicates = true,
  bool manageLibrary = true,
  bool uploads = true,
}) => [
  duplicateReviewAdvertisedProvider.overrideWithValue(duplicates),
  libraryToolsAdvertisedProvider.overrideWithValue(manageLibrary),
  uploadsAdvertisedProvider.overrideWithValue(uploads),
];

/// Every count answered: 12 downloaded tracks, 5 uploads, 2 duplicates.
List<Override> _counts({
  int downloaded = 12,
  Map<UploadItemState, int> uploads = const {.imported: 2, .failed: 3},
  int? duplicates = 2,
}) => [
  downloadedStatsProvider.overrideWith(
    (ref) => Stream.value(
      DownloadsUsage(trackCount: downloaded, bytes: 9000, quality: null),
    ),
  ),
  uploadStateCountsProvider.overrideWith(
    (ref) => Stream.value(groupsByState(uploads)),
  ),
  possibleDuplicatesCountProvider.overrideWith((ref) => duplicates),
];

List<(String, int?)> _lines(List<HomeShortcut> shortcuts) => [
  for (final s in shortcuts) (s.label, s.count),
];

/// Watches Home's shortcuts until they read [expected].
Future<void> _showsLines(
  ProviderContainer container,
  List<(String, int?)> expected,
) => waitForEmission<List<HomeShortcut>>(
  subscribe: (onValue) => container
      .listen(
        homeShortcutsProvider,
        (_, next) => onValue(next),
        fireImmediately: true,
      )
      .close,
  matches: (shortcuts) => equals(expected).matches(_lines(shortcuts), {}),
);

void _offeredTests() {
  group('the offered tools', () {
    test('all of them, each with its own page', () {
      final c = testContainer(overrides: _advertised());
      expect(
        [
          for (final t in c.read(libraryToolsProvider))
            (t.label, t.destination),
        ],
        const [
          ('Conversions', OpenConversions()),
          ('Manage library', OpenManageLibrary()),
          ('Possible duplicates', OpenDuplicates()),
          ('Uploads', OpenUploads()),
          ('Downloads', OpenDownloads()),
          ('Listening stats', OpenStats()),
        ],
      );
    });

    for (final (tool, overrides) in [
      (LibraryTool.possibleDuplicates, _advertised(duplicates: false)),
      (LibraryTool.manageLibrary, _advertised(manageLibrary: false)),
      (LibraryTool.uploads, _advertised(uploads: false)),
    ]) {
      test('only ${tool.label} is absent when the server does not advertise '
          'it', () {
        final c = testContainer(overrides: overrides);
        expect(
          LibraryTool.values.toSet().difference({
            ...c.read(libraryToolsProvider),
          }),
          {tool},
        );
      });
    }

    test('offline with nothing advertised: the three that need no '
        'offer', () {
      final c = testContainer(
        offline: true,
        overrides: _advertised(
          duplicates: false,
          manageLibrary: false,
          uploads: false,
        ),
      );
      expect(c.read(libraryToolsProvider), [
        LibraryTool.conversions,
        LibraryTool.downloads,
        LibraryTool.listeningStats,
      ]);
    });
  });
}

void _shortcutTests() {
  group("Home's shortcuts", () {
    test('in their order, each with its count and its page', () async {
      final c = testContainer(overrides: [..._advertised(), ..._counts()]);
      await _showsLines(c, [
        ('Downloaded', 12),
        ('Uploads', 5),
        ('Possible duplicates', 2),
        ('Listening stats', null),
      ]);
      expect(
        [for (final s in c.read(homeShortcutsProvider)) s.destination],
        const [
          OpenLibrary(downloadedOnly: true),
          OpenUploads(),
          OpenDuplicates(),
          OpenStats(),
        ],
      );
    });

    test('a tool that is not offered is left out', () async {
      final c = testContainer(
        overrides: [
          ..._advertised(uploads: false, duplicates: false),
          ..._counts(),
        ],
      );
      await _showsLines(c, [('Downloaded', 12), ('Listening stats', null)]);
    });

    test('a count of 0 leaves its shortcut out', () async {
      final c = testContainer(
        overrides: [
          ..._advertised(),
          ..._counts(
            downloaded: 0,
            uploads: const {.imported: 0},
            duplicates: 0,
          ),
        ],
      );
      await _showsLines(c, [('Listening stats', null)]);
    });

    test('before the first answers every shortcut stands without a '
        'number', () {
      final c = testContainer(
        overrides: [
          ..._advertised(),
          downloadedStatsProvider.overrideWith((ref) => const Stream.empty()),
          uploadStateCountsProvider.overrideWith((ref) => const Stream.empty()),
          possibleDuplicatesCountProvider.overrideWith(
            (ref) => Completer<int?>().future,
          ),
        ],
      );
      expect(_lines(c.read(homeShortcutsProvider)), [
        ('Downloaded', null),
        ('Uploads', null),
        ('Possible duplicates', null),
        ('Listening stats', null),
      ]);
    });
  });
}

void _uploadCountTests() {
  group('Uploads without an upload', () {
    ProviderContainer containerOn(
      AppDatabase db, [
      List<Override> overrides = const [],
    ]) => testContainer(
      db: db,
      overrides: [
        ..._advertised(duplicates: false),
        downloadedStatsProvider.overrideWith(
          (ref) => Stream.value(
            const DownloadsUsage(trackCount: 1, bytes: 1, quality: null),
          ),
        ),
        ...overrides,
      ],
    );

    test('is left out when the device is bound to a server', () async {
      final db = testDatabase();
      await seedTestBinding(db);
      await _showsLines(containerOn(db), [
        ('Downloaded', 1),
        ('Listening stats', null),
      ]);
    });

    test('stands without a number when it is bound to none', () async {
      final db = testDatabase();
      final groups = StreamController<Map<UploadGroup, int>?>();
      addTearDown(groups.close);
      final c = containerOn(db, [
        uploadStateCountsProvider.overrideWith((ref) => groups.stream),
      ]);
      // A number first, so that the unknown one is seen to arrive.
      groups.add(groupsByState({.failed: 3}));
      await _showsLines(c, [
        ('Downloaded', 1),
        ('Uploads', 3),
        ('Listening stats', null),
      ]);
      groups.add(null);
      await _showsLines(c, [
        ('Downloaded', 1),
        ('Uploads', null),
        ('Listening stats', null),
      ]);

      // Read from the device, it is not known either, and the Uploads page
      // opens all the same.
      final read = containerOn(db);
      final counts = read.listen(uploadStateCountsProvider.future, (_, _) {});
      expect(await counts.read(), isNull);
      final page = Completer<UploadsOverview>();
      read.listen(uploadsOverviewProvider, (_, overview) {
        if (overview != null && !page.isCompleted) page.complete(overview);
      }, fireImmediately: true);
      expect((await page.future).counts.total, 0);
    });
  });
}

void main() {
  _offeredTests();
  _shortcutTests();
  _uploadCountTests();
}
