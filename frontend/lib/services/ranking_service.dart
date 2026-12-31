import 'package:frontend/models/item_kind.dart';
import 'package:frontend/models/listening_stats.dart';
import 'package:frontend/repositories/history_snapshot.dart';
import 'package:frontend/repositories/listening_rank_pagers.dart';
import 'package:riverpod/riverpod.dart';

/// Some rows of a ranking, of tracks, artists or albums.
typedef RankingRows = SnapshotPageResult<RankedEntry<Object>, Object>;

/// Reads the whole rankings of a period, in pages of one snapshot.
class RankingService {
  RankingService(this._snapshots, this._tracks, this._artists, this._albums);

  final HistorySnapshotService _snapshots;
  final TopTracksPager _tracks;
  final TopArtistsPager _artists;
  final TopAlbumsPager _albums;

  /// A new snapshot of [range], the first [limit] rows of the ranking of
  /// [kind] in it, and how many rows the whole ranking has.
  Future<(HistorySnapshotToken, RankingRows, int)> first(
    ItemKind kind,
    StatsRange range,
    int limit,
  ) async {
    final (token, (rows, size)) = await _snapshots.captureWith(
      range,
      attribution: true,
      (token) async => (
        await _rows(kind, token, null, limit),
        (await _keys(kind, token)).length,
      ),
    );
    return (token, rows, size);
  }

  /// The [limit] rows of [token] that follow [after].
  Future<RankingRows> page(
    ItemKind kind,
    HistorySnapshotToken token,
    Object? after,
    int limit,
  ) => _rows(kind, token, after, limit);

  Future<RankingRows> _rows(
    ItemKind kind,
    HistorySnapshotToken token,
    Object? after,
    int limit,
  ) => switch (kind) {
    ItemKind.track => _read(_tracks, token, after, limit),
    ItemKind.artist => _read(_artists, token, after, limit),
    ItemKind.album => _read(_albums, token, after, limit),
  };

  Future<List<Object>> _keys(ItemKind kind, HistorySnapshotToken token) =>
      switch (kind) {
        ItemKind.track => _tracks.allKeys(token),
        ItemKind.artist => _artists.allKeys(token),
        ItemKind.album => _albums.allKeys(token),
      };

  static Future<RankingRows> _read<E extends Object, K extends Object>(
    SnapshotPager<RankedPageEntry<E, K>, RankCursor<K>> pager,
    HistorySnapshotToken token,
    Object? after,
    int limit,
  ) async => switch (await pager.page(token, after as RankCursor<K>?, limit)) {
    SnapshotPage(:final items, :final nextCursor) => SnapshotPage([
      for (final item in items) item.entry,
    ], nextCursor),
    SnapshotExpired() => const SnapshotExpired(),
  };
}

final rankingServiceProvider = Provider<RankingService>(
  (ref) => RankingService(
    ref.read(historySnapshotServiceProvider),
    ref.read(topTracksPagerProvider),
    ref.read(topArtistsPagerProvider),
    ref.read(topAlbumsPagerProvider),
  ),
);
