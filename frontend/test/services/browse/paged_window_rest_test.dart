import 'dart:async';
import 'dart:math';

import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/library_item.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/repositories/table_watch.dart' show burstQuietTime;
import 'package:frontend/services/browse/library_rows.dart';
import 'package:frontend/services/browse/paged_window.dart';

import '../../helpers/library_seed.dart';
import '../../helpers/query_probes.dart';
import '../../helpers/run_async_until.dart';
import '../../helpers/short_timers.dart';
import '../../helpers/test_container.dart';
import '../../helpers/test_database.dart';

final _query = ListQuery(kind: MediaKind.tracks);

bool _readsAPage(String sql) => sql.contains('LIMIT ?');

/// Refuses every read of a page while [isBroken].
class _BrokenPages extends GatedSelects {
  _BrokenPages() : super(where: _readsAPage);

  bool isBroken = true;

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    final rows = await super.runSelect(executor, statement, args);
    if (isBroken && _readsAPage(statement)) throw StateError('no');
    return rows;
  }
}

/// A library of 120 tracks, whose titles are in the order of their numbers.
Future<AppDatabase> _library(GatedSelects gate) async {
  final db = testDatabase(interceptor: gate);
  await seedLibrary(db, [
    for (var n = 1; n <= 120; n++)
      SeedTrack(
        uuid: 'u$n',
        title: 'Song ${'$n'.padLeft(3, '0')}',
        artistId: 1,
        artist: 'Artist',
        albumId: 1,
        album: 'Album',
      ),
  ]);
  return db;
}

Future<void> _retitle(AppDatabase db, String uuid, String title) =>
    (db.update(db.trackmetadata)..where((t) => t.uuidId.equals(uuid))).write(
      TrackmetadataCompanion(title: Value(title)),
    );

/// Lets every read that was started come to its end.
Future<void> _settle(AppDatabase db) async {
  await pumpEventQueue();
  await db.customSelect('SELECT 1').get();
  await pumpEventQueue();
}

List<String?> _titles(PagedWindow<LibraryItem> window) => [
  for (final item in window.items) (item as TrackItem).track.title,
];

/// The list of the tracks as a page holds it, with its first 50 rows read.
/// [page] is paused as the subscriptions of a covered page are.
Future<
  ({
    ProviderSubscription<PagedWindow<LibraryItem>> page,
    PagedWindow<LibraryItem> window,
  })
>
_openList(AppDatabase db) async {
  final container = testContainer(db: db);
  final page = container.listen(libraryRowsProvider(_query), (_, _) {});
  final window = page.read();
  await turnsUntil(() => window.items.length == 50, reason: 'the first page');
  return (page: page, window: window);
}

void main() {
  _coveredTests();
  _onTheWayTests();
  _failedTests();
  _manyStepsTests();
}

void _coveredTests() => group('a list whose page is covered', () {
  test(
    'makes no query at a change, and has it with all its rows when it is '
    'shown again',
    withoutShortWaits(() async {
      final gate = GatedSelects(where: _readsAPage);
      final db = await _library(gate);
      final (:page, :window) = await _openList(db);
      window.loadMore();
      await turnsUntil(() => window.items.length == 100, reason: 'two pages');
      page.pause();
      final before = gate.selects;

      await _retitle(db, 'u1', 'Song 000');
      await _settle(db);

      expect(gate.selects, before);
      expect(_titles(window).first, 'Song 001');
      expect(window.items, hasLength(100));

      page.resume();
      await turnsUntil(
        () => _titles(window).first == 'Song 000',
        reason: 'the change',
      );
      expect(window.items, hasLength(100));
      expect(gate.selects, before + 1);
    }),
  );
});

void _onTheWayTests() => group(
  'an answer on its way when a list is covered',
  () {
    test(
      'of a page that was read is kept for when it is shown again',
      withoutShortWaits(() async {
        final gate = GatedSelects(where: _readsAPage);
        final db = await _library(gate);
        final (:page, :window) = await _openList(db);
        gate.armAt(gate.selects + 1);
        window.loadMore();
        await gate.reached;

        page.pause();
        gate.release();
        await _settle(db);
        expect(window.items, hasLength(50));
        final before = gate.selects;

        page.resume();
        await turnsUntil(() => window.items.length == 100, reason: 'the page');
        expect(_titles(window).toSet(), hasLength(100));
        expect(gate.selects, before);
      }),
    );

    test(
      'of the first page still comes, and the list rests after it',
      withoutShortWaits(() async {
        final gate = GatedSelects(where: _readsAPage)..armAt(1);
        final db = await _library(gate);
        final container = testContainer(db: db);
        final page = container.listen(libraryRowsProvider(_query), (_, _) {});
        final window = page.read();
        await gate.reached;

        page.pause();
        gate.release();
        await turnsUntil(() => window.items.length == 50, reason: 'the page');
        final before = gate.selects;
        await _retitle(db, 'u1', 'Song 000');
        await _settle(db);

        expect(gate.selects, before);
      }),
    );

    testWidgets('that waits for the quiet time is not lost', (tester) async {
      final rows = StreamController<List<int>>();
      addTearDown(rows.close);
      final list = Provider.autoDispose(
        (ref) => startPagedWindow<int>(
          ref,
          ({required limit}) => rows.stream,
          pageSize: 2,
        ),
      );
      final page = testContainer().listen(list, (_, _) {});
      final window = page.read();
      rows.add([1]);
      await tester.pump();
      rows.add([2]);
      await tester.pump();
      expect(window.items, [1]);

      page.pause();
      expect(rows.isPaused, isTrue);
      await tester.pump(burstQuietTime);
      page.resume();
      await tester.pump();

      expect(window.items, [2]);
      await tester.pump(burstQuietTime);
    });
  },
);

void _failedTests() => group('a list that cannot be read', () {
  test(
    'is not read again and again while its page is shown, and rests again '
    'once it was read',
    withoutShortWaits(() async {
      final pages = _BrokenPages();
      final db = await _library(pages);
      final container = testContainer(db: db);
      // As a view model does, which Riverpod pauses until it is built again.
      final shown = Provider.autoDispose(
        (ref) => ref.watch(libraryRowsProvider(_query)).rows,
      );
      final page = container.listen(shown, (_, _) {});
      await turnsUntil(() => page.read().failed, reason: 'the failure');
      for (var turn = 0; turn < 3; turn++) {
        await _settle(db);
      }
      expect(pages.selects, 1);

      pages.isBroken = false;
      await _retitle(db, 'u1', 'Song 000');
      await turnsUntil(() => page.read().items.length == 50, reason: 'rows');
      await _settle(db);
      page.pause();
      final before = pages.selects;
      await _retitle(db, 'u2', 'Song 000');
      await _settle(db);

      expect(pages.selects, before);
    }),
  );
});

void _manyStepsTests() => group('after any run of steps', () {
  test(
    'a list has read nothing while covered, and shows the library with all '
    'its rows when shown',
    withoutShortWaits(() async {
      final gate = GatedSelects(where: _readsAPage);
      final db = await _library(gate);
      final (:page, :window) = await _openList(db);
      final random = Random(3);
      var isCovered = false;
      var first = 'Song 001';
      var rows = 50;

      for (var step = 0; step < 40; step++) {
        final before = gate.selects;
        switch (random.nextInt(4)) {
          case 0:
            if (!isCovered) page.pause();
            isCovered = true;
          case 1:
            if (isCovered) page.resume();
            isCovered = false;
          case 2:
            // It stays before every title of the library.
            first = 'A ${'$step'.padLeft(3, '0')}';
            await _retitle(db, 'u1', first);
          case 3:
            if (!isCovered && rows < 100) {
              window.loadMore();
              rows += 50;
            }
        }
        await _settle(db);
        if (isCovered) {
          expect(gate.selects, before, reason: 'step $step');
        } else {
          await turnsUntil(
            () => window.items.length == rows && _titles(window).first == first,
            reason: 'step $step',
          );
        }
      }
    }),
  );
});
