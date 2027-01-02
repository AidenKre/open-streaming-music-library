// A tap that was stamped by a clock that ran ahead is not listed until its time
// has come: an earlier tap of the same item stands for it.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/repositories/browse_repository.dart';
import 'package:frontend/repositories/history_snapshot.dart';
import 'package:frontend/repositories/recently_played_repository.dart';
import 'package:frontend/repositories/recents_snapshot_pager.dart';

import '../helpers/fake_clock.dart';
import '../helpers/server_binding.dart';
import '../helpers/test_database.dart';
import 'catalog_seed.dart';

late AppDatabase _db;
late CatalogSeed _seed;
late FakeClock _clock;
late RecentlyPlayedRepository _repo;

List<(String, int)> _listed(Iterable<RecentRef> refs) => [
  for (final ref in refs) (ref.ref, ref.occurredAt),
];

void main() {
  setUp(() async {
    _db = testDatabase();
    _seed = CatalogSeed(_db);
    _clock = FakeClock(startUtcMs: 1000);
    _repo = RecentlyPlayedRepository(_db, BrowseRepository(_db), clock: _clock);
    await seedTestBinding(_db, reconciled: true);
    await _seed.artist(1, 'Aria');
    await _seed.album(1, artistId: 1, name: 'One');
    for (final uuid in ['t1', 't2', 't3', 't4']) {
      await _seed.track(uuid, artistId: 1, albumId: 1);
    }
  });

  _snapshotTests();
  _liveTests();
}

void _snapshotTests() {
  test('a snapshot lists what was played up to the moment it was taken, also '
      'after that moment', () async {
    await _seed.click('track', 't1', at: 200);
    await _seed.click('track', 't1', at: 5000);
    await _seed.click('track', 't2', at: 500);
    await _seed.click('track', 't3', at: 1000);
    await _seed.click('track', 't4', at: 1001);
    final pager = RecentsSnapshotPager(
      HistorySnapshotService(_db, clock: _clock),
      _repo,
      SnapshotFreshness(_db),
    );
    final token = await pager.capture(downloadedOnly: false);
    _clock.advance(const Duration(seconds: 10));

    final first = await pager.page(token, null, 2) as SnapshotPage;
    final second =
        await pager.page(token, first.nextCursor as RecentRef, 2)
            as SnapshotPage;

    const listed = [('t3', 1000), ('t2', 500), ('t1', 200)];
    expect(
      _listed([
        for (final row in [...first.items, ...second.items])
          (row as ResolvedRecent).ref,
      ]),
      listed,
    );
    expect(second.nextCursor, isNull);
    expect(_listed(await pager.allRefs(token)), listed);
  });
}

void _liveTests() {
  test('the live list takes the time of each read, not that of its start', () {
    return _expectLive(
      _repo.watchRecent().map((rows) => _listed(rows.map((row) => row.ref))),
      before: [('t1', 200)],
      after: [('t2', 2000), ('t1', 200)],
    );
  });

  test('whether anything was played takes the time of each read too', () async {
    await _seed.click('track', 't1', at: 9000);
    final answers = StreamIterator(_repo.watchHasEligibleHistory());
    addTearDown(answers.cancel);
    await answers.moveNext();
    expect(answers.current, isFalse);

    _clock.advance(const Duration(seconds: 1));
    await _seed.click('track', 't2', at: 2000);
    await answers.moveNext();
    expect(answers.current, isTrue);
  });
}

Future<void> _expectLive(
  Stream<List<(String, int)>> live, {
  required List<(String, int)> before,
  required List<(String, int)> after,
}) async {
  await _seed.click('track', 't1', at: 200);
  await _seed.click('track', 't1', at: 9000);
  final values = StreamIterator(live);
  addTearDown(values.cancel);
  await values.moveNext();
  expect(values.current, before);

  _clock.advance(const Duration(seconds: 1));
  await _seed.click('track', 't2', at: 2000);
  await values.moveNext();
  expect(values.current, after);
}
