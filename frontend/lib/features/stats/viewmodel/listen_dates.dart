import 'package:frontend/models/listening_stats.dart';
import 'package:frontend/repositories/history_snapshot.dart';
import 'package:frontend/repositories/listening_stats_repository.dart';
import 'package:riverpod/riverpod.dart';

/// The first days of the parts of a range that hold a listen of a snapshot.
final listenDatesProvider = FutureProvider.autoDispose
    .family<Set<DateTime>, ({HistorySnapshotToken token, StatsRange range})>(
      (ref, asked) => ref
          .watch(listeningStatsRepositoryProvider)
          .datesWithListens(
            asked.range,
            asked.token.boundaryLocalId,
            asked.token.capturedNowUtcMs,
          ),
    );
