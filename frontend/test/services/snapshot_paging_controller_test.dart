// The shared paging lifecycle, driven through a pager whose every capture,
// page and freshness value the test releases by hand.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/repositories/history_snapshot.dart';
import 'package:frontend/services/snapshot_paging_controller.dart';

typedef _Result = SnapshotPageResult<String, int>;
typedef _Captured = (HistorySnapshotToken, _Result?);

HistorySnapshotToken _token(int boundary) => HistorySnapshotToken(
  boundaryLocalId: boundary,
  historyContentVersion: 1,
  capturedNowUtcMs: 1000,
  filterKey: 'all',
);

class _Pager extends SnapshotPagingController<String, int> {
  final fetches = <(HistorySnapshotToken, int?, Completer<_Result>)>[];
  final captures = <Completer<_Captured>>[];
  final watches = <StreamController<SnapshotStaleness>>[];
  final rows = <String>[];
  int resets = 0;
  int cancels = 0;
  int expirations = 0;
  int closes = 0;

  void start(HistorySnapshotToken token) => startOn(token);
  bool stale(int generation) => isStale(generation);

  Future<void> answer(List<String> items, int? next) =>
      settle(SnapshotPage(items, next));

  Future<void> settle(_Result result) {
    fetches.last.$3.complete(result);
    return pumpEventQueue();
  }

  Future<void> fail() {
    fetches.last.$3.completeError(StateError('read failed'));
    return pumpEventQueue();
  }

  Future<void> emit(SnapshotStaleness value) {
    watches.last.add(value);
    return pumpEventQueue();
  }

  @override
  Future<_Result> fetchPage(HistorySnapshotToken token, int? after) {
    final done = Completer<_Result>();
    fetches.add((token, after, done));
    return done.future;
  }

  @override
  Future<_Captured> captureSnapshot() {
    captures.add(Completer<_Captured>());
    return captures.last.future;
  }

  @override
  Stream<SnapshotStaleness> watchFreshness(HistorySnapshotToken token) {
    watches.add(StreamController<SnapshotStaleness>());
    return watches.last.stream;
  }

  @override
  void onPage(List<String> page, int generation, HistorySnapshotToken token) =>
      rows.addAll(page);

  @override
  void onExpired() => expirations++;

  @override
  void resetRows() {
    resets++;
    rows.clear();
  }

  @override
  void cancelLoaded() => cancels++;

  @override
  void onDispose() => closes++;
}

void main() {
  _pagingTests();
  _retryTests();
  _refreshTests();
  _noticeTests();
  _closeTests();
}

void _pagingTests() {
  group('paging', () {
    test('reads one page at a time after the last cursor', () async {
      final pager = _Pager()..start(_token(5));
      var notified = 0;
      pager.addListener(() => notified++);
      expect(pager.watches, hasLength(1));
      pager.loadMore();
      expect([for (final f in pager.fetches) f.$2], [null]);

      await pager.answer(['a', 'b'], 2);
      expect(pager.rows, ['a', 'b']);
      expect(pager.hasMore, isTrue);
      expect(notified, 1);

      pager
        ..loadMore()
        ..loadMore();
      expect([for (final f in pager.fetches) f.$2], [null, 2]);
      await pager.answer(['c'], null);
      expect(pager.rows, ['a', 'b', 'c']);
      expect(pager.hasMore, isFalse);

      pager.loadMore();
      expect(pager.fetches, hasLength(2));
      expect(pager.snapshotEpoch, 0);
    });
  });
}

void _retryTests() {
  group('retry', () {
    test('repeats a failed page once and keeps the loaded rows', () async {
      final pager = _Pager()..start(_token(5));
      await pager.answer(['a'], 1);
      pager.loadMore();
      await pager.fail();
      expect(pager.failed, isTrue);
      expect(pager.rows, ['a']);
      pager.loadMore();
      expect(pager.fetches, hasLength(2));

      pager
        ..retry()
        ..retry();
      expect(pager.failed, isFalse);
      expect([for (final f in pager.fetches) f.$2], [null, 1, 1]);
      await pager.answer(['b'], null);
      expect(pager.rows, ['a', 'b']);
    });

    test('repeats a failed capture', () async {
      final pager = _Pager()..refresh();
      pager.captures.single.completeError(StateError('capture failed'));
      await pumpEventQueue();
      expect(pager.failed, isTrue);

      pager.retry();
      expect(pager.captures, hasLength(2));
      expect(pager.failed, isFalse);
      expect(pager.fetches, isEmpty);
    });
  });
}

void _refreshTests() {
  group('refresh', () {
    test('starts over and ignores the older snapshot', () async {
      final pager = _Pager()..start(_token(5));
      await pager.answer(['a'], 1);
      await pager.emit(SnapshotStaleness.newActivity);
      pager.loadMore();
      final late = pager.fetches.last.$3;

      pager.refresh();
      expect(pager.snapshotEpoch, 1);
      expect(pager.stale(0), isTrue);
      expect(pager.stale(1), isFalse);
      expect(pager.resets, 1);
      expect(pager.cancels, 1);
      expect(pager.hasMore, isFalse);
      expect(pager.notice, SnapshotStaleness.fresh);
      expect(pager.watches.first.hasListener, isFalse);

      late.complete(const SnapshotPage(['old'], 9));
      await pumpEventQueue();
      expect(pager.rows, isEmpty);

      pager.captures.single.complete((_token(8), null));
      await pumpEventQueue();
      expect(pager.fetches.last.$1, _token(8));
      expect(pager.fetches.last.$2, isNull);
      expect(pager.watches, hasLength(2));
      await pager.answer(['n'], null);
      expect(pager.rows, ['n']);
    });

    test('shows the page the capture read without fetching it again', () async {
      final pager = _Pager()..refresh();
      pager.captures.single.complete((_token(3), const SnapshotPage(['x'], 4)));
      await pumpEventQueue();
      expect(pager.rows, ['x']);
      expect(pager.hasMore, isTrue);
      expect(pager.fetches, isEmpty);
      expect(pager.watches, hasLength(1));

      pager.loadMore();
      expect(pager.fetches.single.$1, _token(3));
      expect(pager.fetches.single.$2, 4);
    });
  });
}

void _noticeTests() {
  group('notice', () {
    test('follows freshness and survives a failed check', () async {
      final pager = _Pager()..start(_token(5));
      await pager.emit(SnapshotStaleness.newActivity);
      expect(pager.notice, SnapshotStaleness.newActivity);
      pager.watches.last.addError(StateError('check failed'));
      await pumpEventQueue();
      expect(pager.notice, SnapshotStaleness.newActivity);
    });

    test('an expired page stops paging for good, keeping the rows', () async {
      final pager = _Pager()..start(_token(5));
      await pager.answer(['a'], 1);
      pager.loadMore();
      await pager.settle(const SnapshotExpired());
      expect(pager.expired, isTrue);
      expect(pager.hasMore, isFalse);
      expect(pager.expirations, 1);
      expect(pager.rows, ['a']);
      expect(pager.notice, SnapshotStaleness.historyChanged);

      await pager.emit(SnapshotStaleness.fresh);
      expect(pager.notice, SnapshotStaleness.historyChanged);
      pager.loadMore();
      expect(pager.fetches, hasLength(2));

      pager.refresh();
      expect(pager.expired, isFalse);
      expect(pager.notice, SnapshotStaleness.fresh);
    });
  });
}

void _closeTests() {
  group('close', () {
    test('releases once and drops everything that arrives later', () async {
      final pager = _Pager()..start(_token(5));
      final late = pager.fetches.single.$3;
      pager
        ..dispose()
        ..dispose();
      expect(pager.closes, 1);
      expect(pager.cancels, 1);
      expect(pager.watches.single.hasListener, isFalse);
      expect(pager.stale(pager.snapshotEpoch), isTrue);

      late.complete(const SnapshotPage(['late'], 2));
      await pumpEventQueue();
      pager
        ..loadMore()
        ..retry()
        ..refresh();
      expect(pager.rows, isEmpty);
      expect(pager.fetches, hasLength(1));
      expect(pager.captures, isEmpty);

      final withMore = _Pager()..start(_token(5));
      await withMore.answer(['a'], 1);
      expect(withMore.hasMore, isTrue);
      withMore
        ..dispose()
        ..loadMore();
      expect(withMore.fetches, hasLength(1));

      final failed = _Pager()..start(_token(5));
      await failed.fail();
      expect(failed.failed, isTrue);
      failed.dispose();
      expect(failed.retry, returnsNormally);
      expect(failed.fetches, hasLength(1));
    });
  });
}
