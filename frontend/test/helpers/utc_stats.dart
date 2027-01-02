// Statistics as a listener in the zone at offset zero sees them.
import 'package:frontend/database/database.dart';
import 'package:frontend/models/listening_stats.dart';
import 'package:frontend/repositories/browse_repository.dart';
import 'package:frontend/repositories/listening_stats_repository.dart';

import 'test_zones.dart';

ListeningStatsRepository utcStatsRepository(AppDatabase db) =>
    ListeningStatsRepository(
      db,
      BrowseRepository(db),
      offsetAt: fixedZone(Duration.zero),
    );

/// The week of 2026-01-03, from Monday.
final weekOfThirdJanuary = LocalWeekRange(
  DateTime.utc(2026, 1, 3),
  firstWeekday: DateTime.monday,
);
