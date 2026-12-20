import 'package:flutter/foundation.dart';
import 'package:frontend/repositories/history_snapshot.dart';

/// The lifecycle shared by the two "See all" pages (the statistics ranking
/// and Recently played): keyset pages of one history snapshot, one
/// request at a time, a freshness watch on the snapshot, Retry for a failed
/// request, and a new snapshot on Refresh.
///
/// * Every new snapshot (Refresh) and dispose bump a generation; a capture,
///   page or freshness value of an older one is ignored.
/// * The freshness watch starts as soon as the snapshot's token is known:
///   before page 1 is read when the token comes first (entry; Recently
///   played's Refresh), or before page 1 is shown when the capture reads
///   both in one transaction (the ranking's Refresh). A change during the
///   first load thus shows the notice.
/// * An expired page stops paging and keeps what is loaded; its notice says
///   history changed and no later freshness value undoes it.
/// * A failure keeps what is loaded; [retry] repeats the failed request once.
///   Nothing runs after the page was closed ([dispose]), Retry included.
///
/// A subclass reads pages ([fetchPage]), captures snapshots
/// ([captureSnapshot]), watches freshness ([watchFreshness]) and keeps its
/// rows ([onPage], [onExpired], [resetRows], [cancelLoaded], [onDispose]).
abstract class SnapshotPagingController<R, K> extends ChangeNotifier {
  /// Another page can be loaded.
  bool get hasMore => throw UnimplementedError();

  /// The last request failed; [retry] repeats it.
  bool get failed => throw UnimplementedError();

  /// The snapshot changed under the list: paging stopped.
  bool get expired => throw UnimplementedError();

  /// Which notice to show: [SnapshotStaleness.fresh] shows none.
  SnapshotStaleness get notice => throw UnimplementedError();

  /// Bumped for every new snapshot; the view resets its scroll position.
  int get snapshotEpoch => throw UnimplementedError();

  /// Reads one page of [token] after [after] (null: page 1).
  @protected
  Future<SnapshotPageResult<R, K>> fetchPage(
    HistorySnapshotToken token,
    K? after,
  );

  /// Captures a new snapshot. A pager that reads page 1 in the capture's
  /// transaction returns it as the second value; null means "not read",
  /// and page 1 is then loaded with [fetchPage].
  @protected
  Future<(HistorySnapshotToken, SnapshotPageResult<R, K>?)> captureSnapshot();

  /// Watches [token] for changes.
  @protected
  Stream<SnapshotStaleness> watchFreshness(HistorySnapshotToken token);

  /// Takes a loaded page's [rows] (appended after what is loaded) of
  /// [token], read for [generation].
  @protected
  void onPage(List<R> rows, int generation, HistorySnapshotToken token);

  /// The page of the snapshot expired: keep what is loaded (none loaded:
  /// an empty list, not "loading").
  @protected
  void onExpired();

  /// A new snapshot starts: forget the loaded rows.
  @protected
  void resetRows();

  /// Stops watching the loaded rows.
  @protected
  void cancelLoaded();

  /// Releases the subclass's own resources when the page closes (after the
  /// watches are cancelled), once.
  @protected
  void onDispose() {}

  /// Whether a continuation of [generation] must be dropped.
  @protected
  bool isStale(int generation) => throw UnimplementedError();

  /// Starts on a snapshot captured elsewhere (page 1 of [token]).
  @protected
  void startOn(HistorySnapshotToken token) => throw UnimplementedError();

  /// Loads the next page (no-op while one is in flight, after a failure or
  /// expiry, when none is left, or after the page was closed).
  void loadMore() => throw UnimplementedError();

  /// Repeats the failed request once; nothing after the page was closed.
  void retry() => throw UnimplementedError();

  /// Captures a new snapshot and starts at page 1.
  void refresh() => throw UnimplementedError();

  @override
  void dispose() {
    super.dispose();
    throw UnimplementedError();
  }
}
