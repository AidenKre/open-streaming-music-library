import 'dart:async';
import 'dart:math';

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
  }) : _pageSize = pageSize,
       _captureSnapshot = capture,
       _readPage = readPage,
       _watchRows = watchRows,
       _watchFreshness = watchFreshness,
       _onExpired = onExpired;

  final int _pageSize;
  final CaptureSnapshot<R, K> _captureSnapshot;
  final ReadSnapshotPage<R, K> _readPage;
  final WatchSnapshotRows<R>? _watchRows;
  final Stream<SnapshotStaleness> Function(HistorySnapshotToken token)?
  _watchFreshness;
  final VoidCallback? _onExpired;

  /// Raised by every new snapshot: a request of an older one is out of date.
  int _generation = 0;
  int _epoch = 0;
  bool _disposed = false;

  HistorySnapshotToken? _token;
  List<R>? _rows;
  K? _cursor;
  bool _hasMore = false;

  bool _inFlight = false;
  bool _failed = false;
  bool _hasFailedRenewal = false;
  VoidCallback? _again;

  /// Whether a read found the snapshot expired and no new one is there yet.
  bool _isSpent = false;

  /// Whether rows after the loaded ones were asked for and are not there yet.
  bool _wantsMore = false;
  SnapshotStaleness _notice = SnapshotStaleness.fresh;

  StreamSubscription<SnapshotStaleness>? _freshness;
  StreamSubscription<List<R>>? _rowWatch;
  bool _isPaused = false;

  /// The snapshot that [rows] are of; null while these are.
  HistorySnapshotToken? get token => _token;

  /// The rows loaded so far, in the order of the snapshot. Null until its first
  /// page is there; empty when it has none, or had expired by then without an
  /// `onExpired`.
  List<R>? get rows => _rows;

  /// Whether another page can be loaded.
  bool get hasMore => _hasMore && !expired;

  /// Whether the last request failed; [retry] repeats it.
  bool get failed => _failed;

  /// Whether that request was for a newer snapshot in the place of [rows], and
  /// not for the rows after them.
  bool get hasFailedRenewal => _hasFailedRenewal;

  /// Whether paging has stopped because the snapshot expired.
  bool get expired => _isSpent && _onExpired == null;

  /// Which notice to show: [SnapshotStaleness.fresh] shows none.
  SnapshotStaleness get notice => _notice;

  /// Raised by [refresh] and not by [renew]: the list then starts at its top.
  int get snapshotEpoch => _epoch;

  /// Starts at the first page of [token], a snapshot taken elsewhere.
  void startOn(HistorySnapshotToken token) {
    if (_disposed) return;
    final generation = _supersede();
    _forgetRows();
    _follow(token);
    _readFirst(generation, token, _pageSize);
  }

  /// Loads the next page. Does nothing before the first rows are there, while a
  /// page is being read, when none is left, and after a failed page, which only
  /// [retry] reads again.
  ///
  /// When [renew] takes the place of the snapshot before the page is there, the
  /// page follows the renewed rows, unless these are already more than before.
  /// The same holds for a page asked for while the snapshot is being renewed.
  void loadMore() {
    final token = _token;
    if (_disposed || token == null || expired) return;
    if (_inFlight || _failed || _isSpent) {
      _wantsMore = true;
      return;
    }
    if (!_hasMore) return;
    _wantsMore = true;
    final after = _cursor;
    _request(
      _generation,
      () => _readPage(token, after, _pageSize),
      (page) => _show(token, page, isFirst: false),
      isNextPage: true,
    );
  }

  /// Repeats the failed request once.
  void retry() {
    final again = _again;
    if (_disposed || again == null) return;
    _clearFailure();
    // Told after it began: a listener that asks for more rows then does not
    // have the same page read twice.
    again();
    notifyListeners();
  }

  /// Forgets the rows, takes a new snapshot and starts at its first page.
  void refresh() {
    if (_disposed) return;
    final generation = _supersede();
    _epoch++;
    _forgetRows();
    notifyListeners();
    _capture(generation, _pageSize);
  }

  /// Takes a new snapshot and reads as many rows of it as were loaded, or a
  /// page when that is more. The old rows and their [token] stay until the new
  /// ones are there, and paging goes on after them.
  void renew() {
    if (_disposed) return;
    final hadFailed = _failed;
    final generation = _supersede();
    _capture(generation, max(_pageSize, _rows?.length ?? 0));
    if (hadFailed) notifyListeners();
  }

  /// Has the answer of every earlier request dropped.
  int _supersede() {
    _inFlight = false;
    _clearFailure();
    return ++_generation;
  }

  void _clearFailure() {
    _failed = false;
    _hasFailedRenewal = false;
    _again = null;
  }

  void _forgetRows() {
    _cancelWatches();
    _token = null;
    _rows = null;
    _cursor = null;
    _hasMore = false;
    _isSpent = false;
    _wantsMore = false;
    _notice = SnapshotStaleness.fresh;
  }

  void _capture(int generation, int limit) =>
      _request(generation, () => _captureSnapshot(limit), (captured) {
        final (token, first) = captured;
        _follow(token);
        if (first == null) {
          _readFirst(generation, token, limit);
        } else {
          _show(token, first, isFirst: true);
        }
      });

  void _readFirst(int generation, HistorySnapshotToken token, int limit) =>
      _request(
        generation,
        () => _readPage(token, null, limit),
        (page) => _show(token, page, isFirst: true),
      );

  /// Hands the answer of [read] to [onAnswer] unless [generation] is over by
  /// then. After a failure [retry] does the same again.
  void _request<T>(
    int generation,
    Future<T> Function() read,
    void Function(T answer) onAnswer, {
    bool isNextPage = false,
  }) {
    bool isLate() => _disposed || generation != _generation;
    // A listener told just before can have asked for a newer snapshot.
    if (isLate()) return;
    _inFlight = true;
    unawaited(
      read().then(
        (answer) {
          if (isLate()) return;
          _inFlight = false;
          onAnswer(answer);
        },
        onError: (Object _) {
          if (isLate()) return;
          _inFlight = false;
          _failed = true;
          _hasFailedRenewal = !isNextPage && _rows != null;
          _again = () =>
              _request(generation, read, onAnswer, isNextPage: isNextPage);
          notifyListeners();
        },
      ),
    );
  }

  void _show(
    HistorySnapshotToken token,
    SnapshotPageResult<R, K> result, {
    required bool isFirst,
  }) {
    switch (result) {
      case SnapshotPage(:final items, :final nextCursor, :final hasMore):
        final wantsMore =
            _wantsMore && isFirst && items.length <= (_rows?.length ?? 0);
        _wantsMore = false;
        _token = token;
        _rows = List.unmodifiable([if (!isFirst) ...?_rows, ...items]);
        _cursor = nextCursor;
        _hasMore = hasMore;
        _followRows(token);
        notifyListeners();
        if (wantsMore) loadMore();
      case SnapshotExpired():
        _isSpent = true;
        if (_onExpired case final tell?) return tell();
        _token ??= token;
        _rows ??= const [];
        _notice = SnapshotStaleness.historyChanged;
        notifyListeners();
    }
  }

  /// Lets [notice] be that of [token], the snapshot to read from now on.
  void _follow(HistorySnapshotToken token) {
    _isSpent = false;
    _notice = SnapshotStaleness.fresh;
    unawaited(_freshness?.cancel());
    _freshness = null;
    final changes = _watchFreshness?.call(token);
    if (changes == null) return;
    late final StreamSubscription<SnapshotStaleness> watch;
    _freshness = watch = changes.listen(
      (value) {
        if (!identical(watch, _freshness) || expired || value == _notice) {
          return;
        }
        _notice = value;
        notifyListeners();
      },
      // A failed check leaves the notice as it was.
      onError: (Object _) {},
    );
  }

  void _followRows(HistorySnapshotToken token) {
    unawaited(_rowWatch?.cancel());
    _rowWatch = null;
    final rows = _rows;
    if (rows == null || rows.isEmpty) return;
    final changes = _watchRows?.call(token, rows);
    if (changes == null) return;
    late final StreamSubscription<List<R>> watch;
    _rowWatch = watch = changes.listen(
      (rows) {
        // What a replaced watch still gives is of fewer rows, or of others.
        if (!identical(watch, _rowWatch)) return;
        _rows = List.unmodifiable(rows);
        notifyListeners();
      },
      // A failed read leaves the rows as they were.
      onError: (Object _) {},
    );
    if (_isPaused) watch.pause();
  }

  /// Stops following what the rows show, while nobody looks at them.
  void pause() {
    if (_isPaused) return;
    _isPaused = true;
    _rowWatch?.pause();
  }

  /// Follows the rows again, and shows what they missed since [pause].
  void resume() {
    if (!_isPaused) return;
    _isPaused = false;
    _rowWatch?.resume();
  }

  void _cancelWatches() {
    unawaited(_freshness?.cancel());
    _freshness = null;
    unawaited(_rowWatch?.cancel());
    _rowWatch = null;
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _cancelWatches();
    super.dispose();
  }
}
