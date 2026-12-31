import 'package:frontend/models/item_kind.dart';
import 'package:frontend/models/listening_stats.dart';
import 'package:frontend/repositories/history_snapshot.dart';
import 'package:frontend/repositories/listening_rank_pagers.dart';
import 'package:frontend/repositories/listening_stats_repository.dart';
import 'package:riverpod/riverpod.dart';

/// Some rows of a ranking, of tracks, artists or albums.
typedef RankingRows = SnapshotPageResult<RankedEntry<Object>, Object>;

/// Reads the whole rankings of a period, in pages of one snapshot.
class RankingService {
  RankingService(this.snapshots, this.tracks, this.artists, this.albums);

  final HistorySnapshotService snapshots;
  final TopTracksPager tracks;
  final TopArtistsPager artists;
  final TopAlbumsPager albums;

  /// A new snapshot of [range], the first [limit] rows of the ranking of
  /// [kind] in it, and how many rows the whole ranking has.
  Future<(HistorySnapshotToken, RankingRows, int)> first(
    ItemKind kind,
    StatsRange range,
    int limit,
  ) => throw UnimplementedError();

  /// The [limit] rows of [token] that follow [after].
  Future<RankingRows> page(
    ItemKind kind,
    HistorySnapshotToken token,
    Object? after,
    int limit,
  ) => throw UnimplementedError();
}

final rankingServiceProvider = Provider<RankingService>(
  (ref) => RankingService(
    ref.read(historySnapshotServiceProvider),
    ref.read(topTracksPagerProvider),
    ref.read(topArtistsPagerProvider),
    ref.read(topAlbumsPagerProvider),
  ),
);
