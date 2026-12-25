import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/repositories/history_snapshot.dart';

/// A list a page shows, as something to play: all of it, not only the rows the
/// page has read. An artist or album in it stands for its tracks.
sealed class PlayableList extends ValueEqual {
  const PlayableList();
}

/// A live list: the rows [query] has when it is played.
final class QueryList extends PlayableList {
  const QueryList(this.query);

  final ListQuery query;

  @override
  List<Object?> get fields => [query];
}

/// What was played lately, as the page has captured it.
final class RecentlyPlayedList extends PlayableList {
  RecentlyPlayedList(List<HistorySnapshotToken> snapshots)
    : snapshots = List.unmodifiable(snapshots);

  /// In page order: one for each kind the page shows, captured by
  /// `RecentsSnapshotPager`.
  final List<HistorySnapshotToken> snapshots;

  @override
  List<Object?> get fields => [snapshots];
}

/// A statistics ranking, the first rank first.
final class RankingList extends PlayableList {
  const RankingList(this.kind, this.snapshot);

  final RankingKind kind;

  /// Captured for a `StatsRange`, with the attribution counter.
  final HistorySnapshotToken snapshot;

  @override
  List<Object?> get fields => [kind, snapshot];
}
