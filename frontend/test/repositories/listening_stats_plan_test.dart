// Statistics are SQL aggregates over the existing history index, never a
// Dart-side scan of events. The query plans are printed as evidence.
import 'package:drift/drift.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/listening_stats.dart';
import 'package:frontend/repositories/browse_repository.dart';
import 'package:frontend/repositories/listening_stats_repository.dart';

import '../helpers/query_probes.dart';
import '../helpers/test_database.dart';
import '../helpers/test_zones.dart';
import 'listening_stats_workbook.dart';

/// Records every SELECT reaching SQLite with its arguments and row count.
class _Recorder extends QueryInterceptor {
  final selects = <({String sql, List<Object?> args, int rows})>[];
  bool on = false;

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    final rows = await super.runSelect(executor, statement, args);
    if (on) selects.add((sql: statement, args: args, rows: rows.length));
    return rows;
  }
}

final _december = LocalMonthRange(2025, 12);

ListeningStatsRepository _utcRepo(AppDatabase db) => ListeningStatsRepository(
  db,
  BrowseRepository(db),
  offsetAt: fixedZone(Duration.zero),
);

void main() {
  final workbook = Workbook.load();
  late AppDatabase db;
  late _Recorder recorder;
  late ListeningStatsRepository repo;
  final now = workbook.cases.first.capturedNowMs;

  setUp(() async {
    recorder = _Recorder();
    db = AppDatabase(memoryExecutor().interceptWith(recorder));
    await workbook.seed(db);
    repo = _utcRepo(db);
  });

  tearDown(() => db.close());

  /// 2000 more listens of the workbook tracks, at twenty instants of
  /// December 2025.
  Future<void> seedMany() => db.batch((b) {
    final tracks = ['t-a', 't-b', 't-c', 't-d', 't-e', 't-gone'];
    for (var i = 0; i < 2000; i++) {
      b.insert(
        db.historyEvents,
        HistoryEventsCompanion.insert(
          eventUuid: 'bulk-$i',
          kind: 'play',
          entityType: 'track',
          entityRef: tracks[i % tracks.length],
          occurredAt: now - 3 * 86400000 - (i % 20) * 1200000,
          secondsPlayed: const Value(31.0),
          trackLength: const Value(200.0),
          pendingUpload: false,
        ),
      );
    }
  });

  Future<List<({String sql, List<Object?> args, int rows})>> record(
    StatsRange range,
  ) async {
    recorder
      ..selects.clear()
      ..on = true;
    await repo.load(range, 1 << 40, now);
    recorder.on = false;
    return List.of(recorder.selects);
  }

  for (final (name, range) in [
    ('a month', _december),
    ('year 2025', LocalYearRange(2025)),
    ('all time', const LocalAllTimeRange()),
  ]) {
    test('$name: a fixed number of grouped queries, none returning events '
        '(no Dart-side scan, no per-card lookup)', () async {
      final small = await record(range);
      await seedMany();
      final large = await record(range);
      expect(
        large.length,
        small.length,
        reason: 'statement count does not grow with history',
      );
      for (var i = 0; i < large.length; i++) {
        expect(
          large[i].rows,
          lessThanOrEqualTo(small[i].rows + 20),
          reason:
              'at most one row more per instant held or ranked entity:\n'
              '${large[i].sql}',
        );
      }
    });
  }

  test('a statistics load sends no statement that counts listens longer than '
      'the per-listen bound', () async {
    for (final range in [_december, const LocalAllTimeRange()]) {
      final statements = await record(range);
      expect(
        statements.where(
          (s) => s.sql.contains('seconds_played > $maxListenSeconds'),
        ),
        isEmpty,
      );
    }
  });

  test(
    'every history query uses the existing kind/occurred_at index',
    () async {
      await seedMany();
      final statements = await record(_december);
      final history = statements.where((s) => s.sql.contains('history_events'));
      expect(history, isNotEmpty);
      for (final s in history) {
        final details = await db.planTextsOf((sql: s.sql, args: s.args));
        // Reason: the query plan in the log is the evidence for the index.
        // ignore: avoid_print
        print('PLAN ${s.sql}\n  ${details.join('\n  ')}');
        expect(
          details.any(
            (d) =>
                d.contains('history_events') &&
                d.contains('idx_history_events_kind_occurred'),
          ),
          isTrue,
          reason: 'history_events read through the kind index:\n$details',
        );
        expect(
          details.where((d) => d.startsWith('SCAN history_events')),
          isEmpty,
          reason: 'no full table scan of history_events:\n$details',
        );
      }
    },
  );
}
