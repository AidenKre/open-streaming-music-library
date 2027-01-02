// What an open list of recently played reads: a further page only its own rows,
// and a burst of writes, as a sync makes it, not once for every write.
import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/playable_list.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/playable_list_repository.dart';
import 'package:frontend/repositories/recently_played_repository.dart';
import 'package:frontend/repositories/recents_snapshot_pager.dart';
import 'package:frontend/repositories/table_watch.dart';
import 'package:frontend/services/snapshot_paging_controller.dart';

import '../helpers/fake_clock.dart';
import '../helpers/query_probes.dart';
import '../helpers/server_binding.dart';
import '../helpers/test_container.dart';
import '../helpers/test_database.dart';
import 'catalog_seed.dart';

late SelectRecorder _reads;
late AppDatabase _db;
final _seeded = <String>{};

/// The tracks t10 to t[last], each tapped once, the highest last.
Future<void> _seedTaps(int last) async {
  final seed = CatalogSeed(_db);
  await seedTestBinding(_db, reconciled: true);
  await seed.artist(1, 'Aria');
  await seed.album(1, artistId: 1, name: 'One');
  for (var n = 10; n <= last; n++) {
    _seeded.add('t$n');
    await seed.track('t$n', artistId: 1, albumId: 1);
    await seed.click('track', 't$n', at: n);
  }
}

Future<void> _rename(String uuid, String title) =>
    (_db.update(_db.trackmetadata)..where((t) => t.uuidId.equals(uuid))).write(
      TrackmetadataCompanion(title: Value(title)),
    );

String? _titleOf(ResolvedRecent row) => (row.entity as TrackUI).title;

/// The tracks that a statement since the last reset was given.
Set<Object?> _tracksAskedFor() => {
  for (final statement in _reads.statements)
    for (final arg in statement.args)
      if (_seeded.contains(arg)) arg,
};

void main() {
  setUp(() {
    _reads = SelectRecorder(capture: true);
    _db = testDatabase(interceptor: _reads);
    _seeded.clear();
  });

  _pageTests();
  _burstTests();
}

void _pageTests() {
  test('ten further pages read their own rows only, and one watch shows a '
      'change in any of them', () async {
    await _seedTaps(31);
    final pager = testContainer(
      db: _db,
      clock: FakeClock(),
    ).read(recentsSnapshotPagerProvider);
    final pages = SnapshotPagingController<ResolvedRecent, RecentRef>(
      pageSize: 2,
      capture: (_) async => (await pager.capture(downloadedOnly: false), null),
      readPage: pager.page,
      watchRows: (token, loaded) =>
          pager.watchLoaded(token, () => [for (final row in loaded()) row.ref]),
    );
    addTearDown(pages.dispose);
    pages.refresh();
    await pumpEventQueue();

    for (var page = 1; page <= 10; page++) {
      _reads.reset();
      pages.loadMore();
      await pumpEventQueue();
      // The row before the page, its two and the one that says more follow.
      final top = 31 - 2 * page;
      expect(_tracksAskedFor(), {
        for (var n = top + 1; n >= top - 2 && n >= 10; n--) 't$n',
      }, reason: 'page $page');
    }
    expect(pages.rows, hasLength(22));

    final changed = Completer<void>();
    pages.addListener(changed.complete);
    await _db.transaction(() async {
      await _rename('t31', 'First');
      await _rename('t10', 'Last');
    });
    await changed.future;
    expect(
      [_titleOf(pages.rows!.first), _titleOf(pages.rows!.last)],
      ['First', 'Last'],
    );
  });
}

void _burstTests() {
  testWidgets('while a sync writes, the loaded rows are read at most once in '
      'each quiet time, and at once at first', (tester) async {
    await _seedTaps(11);
    final repo = testContainer(
      db: _db,
      clock: FakeClock(),
    ).read(recentlyPlayedRepositoryProvider);
    final refs = await repo.eligibleRefs();
    String? title;

    await _expectOnePerPause(
      tester,
      watch: () => repo
          .watchResolved(() => refs)
          .listen((read) => title = _titleOf(read.rows.first)),
      isRead: (sql) => sql.contains('FROM (VALUES'),
      write: (n) => _rename('t11', 'Title $n'),
    );

    expect(title, 'Title 20');
  });

  testWidgets('while a sync writes, whether the list can play is read at most '
      'once in each quiet time, and at once at first', (tester) async {
    await _seedTaps(11);
    final container = testContainer(db: _db, clock: FakeClock());
    final list = RecentlyPlayedList([
      await container
          .read(recentsSnapshotPagerProvider)
          .capture(downloadedOnly: false),
    ]);
    TracksInList? answer;

    await _expectOnePerPause(
      tester,
      watch: () => container
          .read(playableListRepositoryProvider)
          .watchTracksIn(list)
          .listen((value) => answer = value),
      isRead: (sql) => sql.contains('ROW_NUMBER()'),
      write: (n) =>
          (_db.update(_db.tracks)..where((t) => t.uuidId.equals('t11'))).write(
            TracksCompanion(filePath: Value(n.isEven ? '/local/t11' : null)),
          ),
    );

    expect(answer, (any: true, downloaded: true));
  });
}

/// Writes 20 times, 10 ms apart, while [watch] listens: a read at once, one
/// more while the writes go on and one for the last of them.
Future<void> _expectOnePerPause(
  WidgetTester tester, {
  required StreamSubscription<Object?> Function() watch,
  required bool Function(String sql) isRead,
  required Future<void> Function(int n) write,
}) async {
  _reads.reset();
  final watching = watch();
  await tester.pump();
  int reads() => _reads.countMatching(isRead);
  expect(reads(), 1, reason: 'the first read does not wait');

  for (var n = 1; n <= 20; n++) {
    await write(n);
    await tester.pump(const Duration(milliseconds: 10));
  }
  expect(reads(), 2);
  await tester.pump(burstQuietTime);
  expect(reads(), 3);
  await tester.pump(burstQuietTime * 4);
  expect(reads(), 3);

  unawaited(watching.cancel());
  await tester.pump(burstQuietTime);
}
