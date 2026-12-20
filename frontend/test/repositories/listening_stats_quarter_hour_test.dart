// Local statistics read listens in quarter-hour UTC slots. UTC+5:45 puts local
// midnight at 18:15 UTC, inside a UTC half hour and a UTC hour.
import 'package:drift/drift.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/listening_stats.dart';
import 'package:frontend/repositories/browse_repository.dart';
import 'package:frontend/repositories/listening_stats_repository.dart';

import '../helpers/test_database.dart';
import '../helpers/test_zones.dart';

Future<void> _listen(AppDatabase db, int at, double seconds) => db
    .into(db.historyEvents)
    .insert(
      HistoryEventsCompanion.insert(
        eventUuid: 'local-$at',
        kind: 'play',
        entityType: 'track',
        entityRef: 't-1',
        occurredAt: at,
        secondsPlayed: Value(seconds),
        trackLength: const Value(200.0),
        pendingUpload: false,
      ),
    );

void _midnightTests() {
  group('quarter-hour slots at a local midnight', () {
    test('listens a minute apart around it land on their own days', () async {
      final db = testDatabase();
      await _listen(db, utcMs(2026, 6, 16, 18, 5), 31); // 16 Jun 23:50
      await _listen(db, utcMs(2026, 6, 16, 18, 14), 47); // 16 Jun 23:59
      await _listen(db, utcMs(2026, 6, 16, 18, 15), 53); // 17 Jun 00:00
      final repo = ListeningStatsRepository(
        db,
        BrowseRepository(db),
        offsetAt: fixedZone(const Duration(hours: 5, minutes: 45)),
      );
      Future<ListeningStats> load(StatsRange range) =>
          repo.load(range, 1 << 40, utcMs(2027, 3, 1));
      List<double> seconds(ListeningStats s) => [
        for (final b in s.buckets) b.listeningSeconds,
      ];

      final first = await load(LocalDayRange(DateTime.utc(2026, 6, 16)));
      expect(seconds(first)[23], 78);
      expect(first.totals.listeningSeconds, 78);
      final second = await load(LocalDayRange(DateTime.utc(2026, 6, 17)));
      expect(seconds(second)[0], 53);
      expect(second.totals.listeningSeconds, 53);
      final month = await load(LocalMonthRange(2026, 6));
      expect(seconds(month).sublist(15, 17), [78.0, 53.0]);
      expect(month.totals.activeDays, 2);
    });
  });
}

void main() {
  _midnightTests();
}
