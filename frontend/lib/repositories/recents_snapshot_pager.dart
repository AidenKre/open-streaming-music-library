import 'package:frontend/models/media_kind.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/history_snapshot.dart';
import 'package:frontend/repositories/recently_played_repository.dart';
import 'package:riverpod/riverpod.dart';

/// What a snapshot of the recently played lists: only what is on the device or
/// everything, and one kind or all of them.
typedef RecentsFilterKey = ({bool downloadedOnly, MediaKind? kind});

/// Pages a snapshot of what was played, each item once, where it was played
/// last.
class RecentsSnapshotPager implements SnapshotPager<ResolvedRecent, RecentRef> {
  RecentsSnapshotPager(this._snapshots, this._recents, this._freshness);

  final HistorySnapshotService _snapshots;
  final RecentlyPlayedRepository _recents;
  final SnapshotFreshness _freshness;

  /// Staleness of the token, counting only new recents events (clicks):
  /// other history kinds leave it fresh.
  Stream<SnapshotStaleness> watchFreshness(HistorySnapshotToken token) =>
      _freshness.watch(token, kinds: {recentsEventKind});

  /// Captures a token whose filter key is the Downloaded selection and the
  /// kind to list, null for all of them.
  Future<HistorySnapshotToken> capture({
    required bool downloadedOnly,
    MediaKind? kind,
  }) => _snapshots.capture((downloadedOnly: downloadedOnly, kind: kind));

  /// Live hydration of the already loaded rows, which [refs] gives, under the
  /// token's chip and kind; [withPlays] gives the artists' plays the snapshot
  /// holds.
  Stream<WatchedRows<ResolvedRecent>> watchLoaded(
    HistorySnapshotToken token,
    List<RecentRef> Function() refs, {
    bool withPlays = false,
  }) {
    final key = _keyOf(token);
    return _recents.watchResolved(
      refs,
      downloadedOnly: key.downloadedOnly,
      kind: key.kind,
      boundaryLocalId: token.boundaryLocalId,
      withPlays: withPlays,
    );
  }

  RecentsFilterKey _keyOf(HistorySnapshotToken token) {
    final key = token.filterKey;
    if (key is! RecentsFilterKey) {
      throw ArgumentError.value(
        token,
        'token',
        'not captured by RecentsSnapshotPager',
      );
    }
    return key;
  }

  /// Whether [token] was captured with the Downloaded selection.
  bool downloadedOnly(HistorySnapshotToken token) =>
      _keyOf(token).downloadedOnly;

  /// Every ref of the snapshot of [token], in the order of its pages. It does
  /// not ask whether [token] has expired: read it under
  /// `HistorySnapshotService.readUnder` for that.
  Future<List<RecentRef>> allRefs(HistorySnapshotToken token) {
    final key = _keyOf(token);
    return _recents.eligibleRefs(
      boundaryLocalId: token.boundaryLocalId,
      untilUtcMs: token.capturedNowUtcMs,
      downloadedOnly: key.downloadedOnly,
      kind: key.kind,
    );
  }

  @override
  Future<SnapshotPageResult<ResolvedRecent, RecentRef>> page(
    HistorySnapshotToken token,
    RecentRef? after,
    int limit, {
    bool withPlays = false,
  }) {
    final key = _keyOf(token);
    // The boundary applies before dedupe inside the repository; the counters
    // are validated and the rows read in one transaction by readPage.
    return _snapshots.readPage<ResolvedRecent, RecentRef>(
      token,
      limit: limit,
      fetch: (n) => _recents.page(
        boundaryLocalId: token.boundaryLocalId,
        untilUtcMs: token.capturedNowUtcMs,
        after: after,
        limit: n,
        downloadedOnly: key.downloadedOnly,
        kind: key.kind,
        withPlays: withPlays,
      ),
      cursorOf: (r) => r.ref,
    );
  }
}

final recentsSnapshotPagerProvider = Provider<RecentsSnapshotPager>(
  (ref) => RecentsSnapshotPager(
    ref.read(historySnapshotServiceProvider),
    ref.read(recentlyPlayedRepositoryProvider),
    ref.read(snapshotFreshnessProvider),
  ),
);
