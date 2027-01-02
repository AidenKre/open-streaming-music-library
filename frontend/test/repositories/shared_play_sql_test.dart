// The conditions that statistics, recent plays and suggestions share.
import 'package:drift/drift.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/listening_stats.dart';
import 'package:frontend/repositories/browse_repository.dart';
import 'package:frontend/repositories/listening_stats_repository.dart';

import '../helpers/test_database.dart';

void main() {
  _countedPlayTests();
}

/// Listens by name, with the seconds heard and the length of the track.
const _listens = <(String, double, double?)>[
  ('endless, 30 s', 30, double.infinity),
  ('endless, 29 s', 29, double.infinity),
  ('unknown length, 30 s', 30, null),
  ('unknown length, 29 s', 29, null),
  ('length zero, 29 s', 29, 0),
  ('half of 40 s', 20, 40),
  ('less than half of 40 s', 19, 40),
  ('seven days', 604800, 700000),
  ('more than seven days', 604801, 700000),
  ('endless listen', double.infinity, 200),
  ('after the boundary', 60, 60),
];

void _countedPlayTests() {
  test('a play counts from 30 s, or half of a shorter track, whatever the '
      'length says; the boundary is all a reader binds', () async {
    final db = testDatabase();
    for (final (name, seconds, length) in _listens) {
      await db
          .into(db.historyEvents)
          .insert(
            HistoryEventsCompanion.insert(
              eventUuid: name,
              kind: 'play',
              entityType: 'track',
              entityRef: name,
              occurredAt: 1000,
              secondsPlayed: Value(seconds),
              trackLength: Value(length),
              pendingUpload: false,
            ),
          );
    }
    final boundary = _listens.length - 1;

    final counted = await db
        .customSelect(
          'SELECT entity_ref FROM history_events '
          'WHERE $playRowFilterSql AND $qualifiedPlaySql ORDER BY local_id',
          variables: [Variable.withInt(boundary)],
        )
        .get();
    expect(
      [for (final row in counted) row.read<String>('entity_ref')],
      ['endless, 30 s', 'unknown length, 30 s', 'half of 40 s', 'seven days'],
    );

    final stats = await ListeningStatsRepository(
      db,
      BrowseRepository(db),
    ).load(const LocalAllTimeRange(), boundary, 2000);
    expect(stats.totals.qualifiedPlays, 4);
  });
}
