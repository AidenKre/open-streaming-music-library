// `ListeningStatsRepository.hasListens(boundary)` tells "no listening
// history at all" (the empty copy) apart from "history exists but the
// chosen range has none" (zeros). It is true exactly when a row that a
// statistic could ever count exists within the insertion boundary: a
// `kind='play'`, `entity_type='track'` event with positive finite seconds,
// whatever its date (a future-dated listen is history that counts later).
import 'package:drift/drift.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/listening_stats.dart';
import 'package:frontend/repositories/browse_repository.dart';
import 'package:frontend/repositories/listening_stats_repository.dart';

import '../helpers/test_database.dart';
import '../helpers/test_zones.dart';

void main() {
  late AppDatabase db;
  late ListeningStatsRepository repo;
  var n = 0;

  setUp(() {
    db = testDatabase();
    repo = ListeningStatsRepository(
      db,
      BrowseRepository(db),
      offsetAt: fixedZone(Duration.zero),
    );
    n = 0;
  });

  /// Inserts one history row and returns its local id.
  Future<int> insert({
    String kind = 'play',
    String entityType = 'track',
    double? seconds = 60,
    int atMs = 1700000000000,
    bool pending = false,
  }) {
    n++;
    return db
        .into(db.historyEvents)
        .insert(
          HistoryEventsCompanion.insert(
            eventUuid: 'ev-$n',
            kind: kind,
            entityType: entityType,
            entityRef: 'track-$n',
            occurredAt: atMs,
            secondsPlayed: Value(seconds),
            pendingUpload: pending,
          ),
        );
  }

  test('an empty history has no listens', () async {
    expect(await repo.hasListens(0), isFalse);
    expect(await repo.hasListens(1000), isFalse);
  });

  test('one counted play is a listen', () async {
    final id = await insert();
    expect(await repo.hasListens(id), isTrue);
  });

  test('rows a statistic never counts are not listens', () async {
    await insert(kind: 'clicked');
    await insert(entityType: 'album');
    await insert(seconds: null);
    await insert(seconds: 0);
    await insert(seconds: -5);
    final last = await insert(seconds: double.infinity);
    expect(await repo.hasListens(last), isFalse);
  });

  test('the boundary bounds the answer: a later listen is not seen', () async {
    final click = await insert(kind: 'clicked');
    final play = await insert();
    expect(await repo.hasListens(click), isFalse);
    expect(await repo.hasListens(play), isTrue);
  });

  test('a future-dated listen is history (it counts at its time)', () async {
    final id = await insert(atMs: DateTime.utc(2999).millisecondsSinceEpoch);
    expect(await repo.hasListens(id), isTrue);
  });

  test('a listen from any year counts, not only the current range', () async {
    final id = await insert(atMs: DateTime.utc(2001, 3).millisecondsSinceEpoch);
    expect(await repo.hasListens(id), isTrue);
  });

  group('pendingListens', () {
    final now = DateTime.utc(2026, 11, 18, 12).millisecondsSinceEpoch;

    // A future-dated pending listen is "not counted yet" on the page, so
    // it is not among the listens the totals include.
    test('counts only counted plays still waiting to upload', () async {
      await insert(pending: true);
      await insert(
        pending: true,
        atMs: DateTime.utc(2999).millisecondsSinceEpoch,
      );
      await insert();
      await insert(kind: 'clicked', pending: true);
      await insert(seconds: 0, pending: true);
      await insert(seconds: null, pending: true);
      final last = await insert(entityType: 'album', pending: true);
      expect(
        await repo.pendingListens(const LocalAllTimeRange(), last, now),
        1,
      );
    });

    test('the boundary bounds the count', () async {
      final first = await insert(pending: true);
      await insert(pending: true);
      expect(
        await repo.pendingListens(const LocalAllTimeRange(), first, now),
        1,
      );
      expect(await repo.pendingListens(const LocalAllTimeRange(), 0, now), 0);
    });

    // "Includes N listens from this device not uploaded yet" speaks of
    // the totals on screen: only listens inside the shown range count.
    test('pendingListens counts only listens inside the shown range', () async {
      const day = 86400000;
      await insert(pending: true, atMs: now - 3 * day);
      await insert(pending: true, atMs: now - 40 * day);
      await insert(
        pending: true,
        atMs: DateTime.utc(2999).millisecondsSinceEpoch,
      );
      final last = await insert(atMs: now - day);
      expect(
        await repo.pendingListens(
          LocalWeekRange(
            DateTime.utc(2026, 11, 18),
            firstWeekday: DateTime.monday,
          ),
          last,
          now,
        ),
        1,
      );
      expect(
        await repo.pendingListens(const LocalAllTimeRange(), last, now),
        2,
      );
    });
  });
}
