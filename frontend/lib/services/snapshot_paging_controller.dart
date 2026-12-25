import 'package:flutter/foundation.dart';
import 'package:frontend/repositories/history_snapshot.dart';

/// Takes a new snapshot. A read that also has the first [limit] rows, of the
/// same moment, gives them as the second value; null means they are not read.
typedef CaptureSnapshot<R, K> =
    Future<(HistorySnapshotToken, SnapshotPageResult<R, K>?)> Function(
      int limit,
    );

/// Reads the [limit] rows of [token] that follow [after], or the first ones
/// when that is null.
typedef ReadSnapshotPage<R, K> =
    Future<SnapshotPageResult<R, K>> Function(
      HistorySnapshotToken token,
      K? after,
      int limit,
    );

/// Gives the loaded [rows] of [token] again each time what they show changes.
typedef WatchSnapshotRows<R> =
    Stream<List<R>> Function(HistorySnapshotToken token, List<R> rows);

/// The rows of one snapshot of the listening history, read page by page, one
/// request at a time. Its owner says how they are read and listens to it.
///
/// The order and the set of the rows are frozen, so nothing moves while the
/// user pages. A `PagedWindow` is for a list that follows the library instead.
///
/// * The answer of a request for a snapshot that has been replaced, or after
///   [dispose], is dropped. Nothing runs after [dispose].
/// * A failure keeps the rows, and [retry] repeats the failed request once.
class SnapshotPagingController<R, K> extends ChangeNotifier {
  /// Reads nothing until [startOn], [refresh] or [renew].
  ///
  /// Without [watchRows] the rows stay as they were read. With
  /// [watchFreshness], [notice] follows it from the moment the snapshot is
  /// known, so a change during the first read counts.
  ///
  /// [onExpired] hears once of a snapshot that has expired. The rows stay, and
  /// it is for the owner to call [renew]. Without it paging stops, [expired] is
  /// true and [notice] says that the history changed, until [refresh].
  SnapshotPagingController({
    required int pageSize,
    required CaptureSnapshot<R, K> capture,
    required ReadSnapshotPage<R, K> readPage,
    WatchSnapshotRows<R>? watchRows,
    Stream<SnapshotStaleness> Function(HistorySnapshotToken token)?
    watchFreshness,
    VoidCallback? onExpired,
  });

  /// The snapshot that [rows] are of; null while these are.
  HistorySnapshotToken? get token => throw UnimplementedError();

  /// The rows loaded so far, in the order of the snapshot. Null until its first
  /// page is there; empty when it has none, or had expired by then without an
  /// `onExpired`.
  List<R>? get rows => throw UnimplementedError();

  /// Whether another page can be loaded.
  bool get hasMore => throw UnimplementedError();

  /// Whether the last request failed; [retry] repeats it.
  bool get failed => throw UnimplementedError();

  /// Whether paging has stopped because the snapshot expired.
  bool get expired => throw UnimplementedError();

  /// Which notice to show: [SnapshotStaleness.fresh] shows none.
  SnapshotStaleness get notice => throw UnimplementedError();

  /// Raised by [refresh] and not by [renew]: the list then starts at its top.
  int get snapshotEpoch => throw UnimplementedError();

  /// Starts at the first page of [token], a snapshot taken elsewhere.
  void startOn(HistorySnapshotToken token) => throw UnimplementedError();

  /// Loads the next page. Does nothing while a request is under way, after a
  /// failure or expiry, and when no page is left.
  void loadMore() => throw UnimplementedError();

  /// Repeats the failed request once.
  void retry() => throw UnimplementedError();

  /// Forgets the rows, takes a new snapshot and starts at its first page.
  void refresh() => throw UnimplementedError();

  /// Takes a new snapshot and reads as many rows of it as were loaded, or a
  /// page when that is more. The old rows and their [token] stay until the new
  /// ones are there, and paging goes on after them.
  void renew() => throw UnimplementedError();
}
