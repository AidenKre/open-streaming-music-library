// The paging of one snapshot after the other, over reads whose every answer the
// test gives by hand.
import 'dart:async';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/repositories/history_snapshot.dart';
import 'package:frontend/services/snapshot_paging_controller.dart';

typedef _Result = SnapshotPageResult<String, int>;
typedef _Captured = (HistorySnapshotToken, _Result?);
typedef _Fetch = ({
  HistorySnapshotToken token,
  int? after,
  int limit,
  Completer<_Result> answer,
});
typedef _RowWatch = ({
  HistorySnapshotToken token,
  List<String> Function() loaded,
  StreamController<WatchedRows<String>> changes,
});

HistorySnapshotToken _token(int boundary) => HistorySnapshotToken(
  boundaryLocalId: boundary,
  historyContentVersion: 1,
  capturedNowUtcMs: 1000,
  filterKey: 'all',
);

const _pageSize = 2;

/// The owner of a pager: it holds every read until the test answers it.
class _Owner {
  _Owner({this.onExpired});

  /// Takes a new snapshot as soon as it hears that one has expired.
  factory _Owner.renewing() {
    late final _Owner owner;
    return owner = _Owner(onExpired: () => owner.pager.renew());
  }

  final void Function()? onExpired;
  int expirations = 0;
  final fetches = <_Fetch>[];
  final captures = <({int limit, Completer<_Captured> answer})>[];
  final watches = <StreamController<SnapshotStaleness>>[];
  final rowWatches = <_RowWatch>[];

  late final pager = SnapshotPagingController<String, int>(
    pageSize: _pageSize,
    capture: (limit) {
      captures.add((limit: limit, answer: Completer()));
      return captures.last.answer.future;
    },
    readPage: (token, after, limit) {
      fetches.add((
        token: token,
        after: after,
        limit: limit,
        answer: Completer(),
      ));
      return fetches.last.answer.future;
    },
    watchRows: (token, loaded) {
      rowWatches.add((
        token: token,
        loaded: loaded,
        changes: StreamController(),
      ));
      return rowWatches.last.changes.stream;
    },
    watchFreshness: (token) {
      watches.add(StreamController());
      return watches.last.stream;
    },
    onExpired: switch (onExpired) {
      null => null,
      final hear => () {
        expirations++;
        hear();
      },
    },
  );

  /// What followed each fetch so far: its cursor.
  List<int?> get cursors => [for (final fetch in fetches) fetch.after];

  Future<void> answer(List<String> items, int? next) =>
      settle(SnapshotPage(items, next));

  Future<void> settle(_Result result) {
    fetches.last.answer.complete(result);
    return pumpEventQueue();
  }

  Future<void> fail() {
    fetches.last.answer.completeError(StateError('read failed'));
    return pumpEventQueue();
  }

  Future<void> grant(HistorySnapshotToken token, [_Result? first]) {
    captures.last.answer.complete((token, first));
    return pumpEventQueue();
  }

  Future<void> emit(SnapshotStaleness value) {
    watches.last.add(value);
    return pumpEventQueue();
  }

  /// [watch] read all rows that are loaded, and they are [rows] now.
  Future<void> change(_RowWatch watch, List<String> rows) {
    watch.changes.add((asked: watch.loaded().length, rows: rows));
    return pumpEventQueue();
  }

  /// Loads the rows a, b and c of the snapshot 5, of which more follow.
  Future<void> loadThree() async {
    pager.startOn(_token(5));
    await answer(['a', 'b'], 2);
    pager.loadMore();
    await answer(['c'], 3);
  }
}

void main() {
  _pagingTests();
  _rowTests();
  _laterPageTests();
  _pauseTests();
  _retryTests();
  _refreshTests();
  _renewTests();
  _renewFailureTests();
  _wantedPageTests();
  _noticeTests();
  _expiryTests();
  _closeTests();
  _manyStepsTests();
}

void _pagingTests() {
  group('paging', () {
    test('reads one page at a time after the last cursor', () async {
      final owner = _Owner();
      final pager = owner.pager..startOn(_token(5));
      var notified = 0;
      pager.addListener(() => notified++);
      expect(owner.watches, hasLength(1));
      expect(pager.rows, isNull);
      pager.loadMore();
      expect(owner.cursors, [null]);

      await owner.answer(['a', 'b'], 2);
      expect(pager.rows, ['a', 'b']);
      expect(pager.token, _token(5));
      expect(pager.hasMore, isTrue);
      expect(notified, 1);

      pager
        ..loadMore()
        ..loadMore();
      expect(owner.cursors, [null, 2]);
      expect([for (final f in owner.fetches) f.limit], [_pageSize, _pageSize]);
      await owner.answer(['c'], null);
      expect(pager.rows, ['a', 'b', 'c']);
      expect(pager.hasMore, isFalse);

      pager.loadMore();
      expect(owner.fetches, hasLength(2));
      expect(pager.snapshotEpoch, 0);
    });
  });
}

void _rowTests() {
  group('the loaded rows', () {
    test(
      'are watched all together after each page, and change in place',
      () async {
        final owner = _Owner();
        await owner.loadThree();
        final watch = owner.rowWatches.single;
        expect(watch.token, _token(5));
        expect(watch.loaded(), ['a', 'b', 'c']);

        await owner.change(watch, ['a', 'C']);
        expect(owner.pager.rows, ['a', 'C']);
        expect(watch.loaded(), ['a', 'C'], reason: 'b is not asked for again');
        expect(owner.pager.hasMore, isTrue);
        owner.pager.loadMore();
        expect(owner.fetches.last.after, 3);
        await owner.answer(['d'], null);
        expect(owner.pager.rows, ['a', 'C', 'd']);
      },
    );

    test('stay as they are when their watch fails', () async {
      final owner = _Owner();
      await owner.loadThree();
      owner.rowWatches.last.changes.addError(StateError('watch failed'));
      await pumpEventQueue();
      expect(owner.pager.rows, ['a', 'b', 'c']);
      expect(owner.pager.failed, isFalse);
    });
  });
}

void _laterPageTests() {
  group('a further page', () {
    test(
      'ten of them are followed by the one watch of the first page',
      () async {
        final owner = _Owner()..pager.startOn(_token(5));
        await owner.answer(['0'], 0);
        for (var page = 1; page <= 10; page++) {
          owner.pager.loadMore();
          await owner.answer(['$page'], page);
        }
        final all = [for (var page = 0; page <= 10; page++) '$page'];
        expect(owner.rowWatches.single.loaded(), all);
        expect(owner.pager.rows, all);
      },
    );

    test('stays when a read that began before it ends after it', () async {
      final owner = _Owner()..pager.startOn(_token(5));
      await owner.answer(['a', 'b'], 2);
      final watch = owner.rowWatches.single;
      final asked = watch.loaded().length;
      owner.pager.loadMore();
      await owner.answer(['c', 'd'], 4);

      // Of the two it asked for, `a` is gone.
      watch.changes.add((asked: asked, rows: ['B']));
      await pumpEventQueue();
      expect(owner.pager.rows, ['B', 'c', 'd']);
    });
  });
}

void _pauseTests() {
  test('while it is paused the rows are not followed, also those of a page '
      'that comes meanwhile', () async {
    final owner = _Owner();
    final pager = owner.pager..startOn(_token(5));
    await owner.answer(['a'], 1);
    final watch = owner.rowWatches.single;
    pager.pause();
    expect(watch.changes.isPaused, isTrue);
    pager.loadMore();
    await owner.answer(['b'], null);
    expect(owner.rowWatches, hasLength(1));
    expect(watch.changes.isPaused, isTrue);
    await owner.change(watch, ['A', 'B']);
    expect(pager.rows, ['a', 'b']);

    pager.resume();
    await pumpEventQueue();
    expect(watch.changes.isPaused, isFalse);
    expect(pager.rows, ['A', 'B']);
  });
}

void _retryTests() {
  group('retry', () {
    test('repeats a failed page once and keeps the loaded rows', () async {
      final owner = _Owner();
      final pager = owner.pager..startOn(_token(5));
      await owner.answer(['a'], 1);
      pager.loadMore();
      await owner.fail();
      expect(pager.failed, isTrue);
      expect(pager.rows, ['a']);
      pager.loadMore();
      expect(owner.fetches, hasLength(2));

      pager
        ..retry()
        ..retry();
      expect(pager.failed, isFalse);
      expect(owner.cursors, [null, 1, 1]);
      await owner.answer(['b'], null);
      expect(pager.rows, ['a', 'b']);
    });

    for (final (name, again, reads) in [
      ('retry', (SnapshotPagingController<String, int> p) => p.retry(), 3),
      ('renew', (SnapshotPagingController<String, int> p) => p.renew(), 2),
    ]) {
      test('$name reads one page also when a listener asks for more rows as '
          'soon as it hears of it', () async {
        final owner = _Owner();
        final pager = owner.pager..startOn(_token(5));
        await owner.answer(['a'], 1);
        await owner.change(owner.rowWatches.single, []);
        pager.loadMore();
        await owner.fail();
        pager.addListener(() {
          if (pager.rows!.isEmpty) pager.loadMore();
        });

        again(pager);
        await pumpEventQueue();
        expect(owner.fetches, hasLength(reads));
      });
    }

    test('repeats a failed capture', () async {
      final owner = _Owner();
      final pager = owner.pager..refresh();
      owner.captures.single.answer.completeError(StateError('capture failed'));
      await pumpEventQueue();
      expect(pager.failed, isTrue);

      pager.retry();
      expect(owner.captures, hasLength(2));
      expect(pager.failed, isFalse);
      expect(owner.fetches, isEmpty);
    });
  });
}

void _refreshTests() {
  group('refresh', () {
    test('starts over and ignores the older snapshot', () async {
      final owner = _Owner();
      final pager = owner.pager..startOn(_token(5));
      await owner.answer(['a'], 1);
      await owner.emit(SnapshotStaleness.newActivity);
      pager.loadMore();
      final late = owner.fetches.last.answer;

      pager.refresh();
      expect(pager.snapshotEpoch, 1);
      expect(pager.rows, isNull);
      expect(pager.token, isNull);
      expect(owner.rowWatches.single.changes.hasListener, isFalse);
      expect(pager.hasMore, isFalse);
      expect(pager.notice, SnapshotStaleness.fresh);
      expect(owner.watches.first.hasListener, isFalse);

      late.complete(const SnapshotPage(['old'], 9));
      await pumpEventQueue();
      expect(pager.rows, isNull);

      await owner.grant(_token(8));
      expect(owner.captures.single.limit, _pageSize);
      expect(owner.fetches.last.token, _token(8));
      expect(owner.fetches.last.after, isNull);
      expect(owner.watches, hasLength(2));
      await owner.answer(['n'], null);
      expect(pager.rows, ['n']);
    });

    test('shows the page the capture read without fetching it again', () async {
      final owner = _Owner();
      final pager = owner.pager..refresh();
      await owner.grant(_token(3), const SnapshotPage(['x'], 4));
      expect(pager.rows, ['x']);
      expect(pager.hasMore, isTrue);
      expect(owner.fetches, isEmpty);
      expect(owner.watches, hasLength(1));

      pager.loadMore();
      expect(owner.fetches.single.token, _token(3));
      expect(owner.fetches.single.after, 4);
    });
  });
}

void _renewTests() {
  group('renew', () {
    test('keeps the rows until as many of the new snapshot are there, and '
        'pages on after them', () async {
      final owner = _Owner();
      final pager = owner.pager;
      await owner.loadThree();

      pager.renew();
      expect(owner.captures.single.limit, 3);
      await owner.change(owner.rowWatches.last, ['a', 'B', 'c']);
      expect(pager.rows, ['a', 'B', 'c'], reason: 'they are still followed');
      await owner.grant(_token(8));
      expect(pager.token, _token(5));
      expect(pager.rows, ['a', 'B', 'c']);
      final read = owner.fetches.last;
      expect((read.token, read.after, read.limit), (_token(8), null, 3));
      pager.loadMore();
      expect(owner.fetches.last, read, reason: 'a request is under way');

      await owner.answer(['n', 'a', 'B'], 7);
      expect(pager.token, _token(8));
      expect(pager.rows, ['n', 'a', 'B']);
      expect(pager.snapshotEpoch, 0);
      expect(owner.rowWatches.first.changes.hasListener, isFalse);
      expect(owner.rowWatches.last.token, _token(8));

      pager.loadMore();
      expect(
        (owner.fetches.last.token, owner.fetches.last.after),
        (_token(8), 7),
      );
      expect(owner.fetches.last.limit, _pageSize);
      await owner.answer(['c'], null);
      expect(pager.rows, ['n', 'a', 'B', 'c']);
    });

    test('asks for a page when less was loaded, and takes the rows the capture '
        'read', () async {
      final owner = _Owner();
      final pager = owner.pager..startOn(_token(5));
      await owner.answer(['a'], null);
      pager.renew();
      expect(owner.captures.single.limit, _pageSize);
      await owner.grant(_token(8), const SnapshotPage(['n', 'a'], 4));
      expect(pager.rows, ['n', 'a']);
      expect(pager.hasMore, isTrue);
      expect(owner.fetches, hasLength(1));
    });

    test('drops the answer for a page of the snapshot before, and that of the '
        'renewal before', () async {
      final owner = _Owner();
      final pager = owner.pager;
      await owner.loadThree();
      pager.loadMore();
      final page = owner.fetches.last.answer;
      pager
        ..renew()
        ..renew();
      expect([for (final c in owner.captures) c.limit], [3, 3]);
      await owner.grant(_token(9), const SnapshotPage(['x', 'y', 'z'], null));

      page.complete(const SnapshotPage(['old'], null));
      owner.captures.first.answer.complete((
        _token(8),
        const SnapshotPage(['old'], 1),
      ));
      await pumpEventQueue();
      expect(pager.token, _token(9));
      expect(pager.rows, ['x', 'y', 'z']);
      expect(pager.hasMore, isFalse);
    });
  });
}

void _renewFailureTests() {
  group('a renewal that fails', () {
    test('keeps the rows, and retry takes the snapshot', () async {
      final owner = _Owner();
      final pager = owner.pager;
      await owner.loadThree();
      pager.renew();
      owner.captures.last.answer.completeError(StateError('capture failed'));
      await pumpEventQueue();
      expect(pager.failed, isTrue);
      expect(pager.token, _token(5));
      expect(pager.rows, ['a', 'b', 'c']);

      pager.retry();
      expect(pager.failed, isFalse);
      expect(pager.hasFailedRenewal, isFalse);
      expect([for (final c in owner.captures) c.limit], [3, 3]);
      await owner.grant(_token(8), const SnapshotPage(['n', 'a', 'b'], 3));
      expect(pager.rows, ['n', 'a', 'b']);
    });

    test('is told apart from a page after the rows and from a first read, '
        'also when it fails again', () async {
      final owner = _Owner()..pager.startOn(_token(5));
      final pager = owner.pager;
      await owner.fail();
      expect((pager.failed, pager.hasFailedRenewal), (true, false));

      pager.retry();
      await owner.answer(['a', 'b'], 2);
      pager.loadMore();
      for (var times = 0; times < 2; times++) {
        await owner.fail();
        expect((pager.failed, pager.hasFailedRenewal), (true, false));
        pager.retry();
      }

      pager.renew();
      await owner.grant(_token(8));
      for (var times = 0; times < 2; times++) {
        await owner.fail();
        expect((pager.failed, pager.hasFailedRenewal), (true, true));
        pager.retry();
        expect(pager.hasFailedRenewal, isFalse);
      }
    });

    test('keeps the rows, and retry reads as many of them', () async {
      final owner = _Owner();
      final pager = owner.pager;
      await owner.loadThree();
      pager.renew();
      await owner.grant(_token(8));
      await owner.fail();
      expect(pager.failed, isTrue);
      expect(pager.token, _token(5));
      expect(pager.rows, ['a', 'b', 'c']);

      pager.retry();
      final again = owner.fetches.last;
      expect((again.token, again.after, again.limit), (_token(8), null, 3));
      await owner.answer(['n', 'a', 'b'], 3);
      expect(pager.token, _token(8));
      expect(pager.rows, ['n', 'a', 'b']);
    });
  });
}

void _wantedPageTests() {
  group('a page asked for', () {
    /// The renewed rows of the snapshot 8 are followed by the page after them.
    Future<void> expectPageFollows(_Owner owner) async {
      final reads = owner.fetches.length;
      await owner.grant(_token(8), const SnapshotPage(['n', 'a', 'b'], 7));
      expect(owner.pager.rows, ['n', 'a', 'b']);
      expect(owner.fetches, hasLength(reads + 1));
      final page = owner.fetches.last;
      expect((page.token, page.after, page.limit), (_token(8), 7, _pageSize));
      await owner.answer(['c', 'd'], 9);
      expect(owner.pager.rows, ['n', 'a', 'b', 'c', 'd']);
      expect(owner.pager.hasMore, isTrue);
      expect(owner.fetches, hasLength(reads + 1), reason: 'one page only');
    }

    test('during a renewal follows the renewed rows', () async {
      final owner = _Owner();
      await owner.loadThree();
      owner.pager
        ..renew()
        ..loadMore();
      await expectPageFollows(owner);
    });

    test('of a snapshot that has expired follows the renewed rows', () async {
      final owner = _Owner.renewing();
      await owner.loadThree();
      owner.pager.loadMore();
      await owner.settle(const SnapshotExpired());
      await expectPageFollows(owner);
    });

    test('before a renewal that drops it follows the renewed rows', () async {
      final owner = _Owner();
      await owner.loadThree();
      owner.pager
        ..loadMore()
        ..renew();
      await expectPageFollows(owner);
    });

    test('is not read when the renewed rows are more than before, or the '
        'last', () async {
      for (final (rows, next) in [
        (['n', 'a'], 4),
        (['n'], null),
      ]) {
        final owner = _Owner()..pager.startOn(_token(5));
        await owner.answer(['a'], 1);
        owner.pager
          ..renew()
          ..loadMore();
        await owner.grant(_token(8), SnapshotPage(rows, next));
        expect(owner.pager.rows, rows);
        expect(owner.fetches, hasLength(1));
      }
    });

    test('is forgotten by refresh and startOn', () async {
      for (final startOver in <void Function(_Owner)>[
        (owner) => owner.pager.refresh(),
        (owner) => owner.pager.startOn(_token(8)),
      ]) {
        final owner = _Owner();
        await owner.loadThree();
        owner.pager
          ..renew()
          ..loadMore();
        startOver(owner);
        if (owner.captures.length == 2) await owner.grant(_token(8));
        await owner.answer(const [], 1);
        expect(owner.pager.rows, isEmpty);
        expect(owner.fetches, hasLength(3));
      }
    });
  });
}

void _noticeTests() {
  group('notice', () {
    test('follows freshness and survives a failed check', () async {
      final owner = _Owner();
      final pager = owner.pager..startOn(_token(5));
      await owner.emit(SnapshotStaleness.newActivity);
      expect(pager.notice, SnapshotStaleness.newActivity);
      owner.watches.last.addError(StateError('check failed'));
      await pumpEventQueue();
      expect(pager.notice, SnapshotStaleness.newActivity);
    });

    test('an expired page stops paging for good, keeping the rows', () async {
      final owner = _Owner();
      final pager = owner.pager..startOn(_token(5));
      await owner.answer(['a'], 1);
      pager.loadMore();
      await owner.settle(const SnapshotExpired());
      expect(pager.expired, isTrue);
      expect(pager.hasMore, isFalse);
      expect(pager.rows, ['a']);
      expect(pager.notice, SnapshotStaleness.historyChanged);

      await owner.emit(SnapshotStaleness.fresh);
      expect(pager.notice, SnapshotStaleness.historyChanged);
      pager.loadMore();
      expect(owner.fetches, hasLength(2));

      pager.refresh();
      expect(pager.expired, isFalse);
      expect(pager.notice, SnapshotStaleness.fresh);
    });
  });
}

void _expiryTests() {
  group('an expired page', () {
    test('of a snapshot without rows yet leaves none', () async {
      final owner = _Owner()..pager.startOn(_token(5));
      await owner.settle(const SnapshotExpired());
      expect(owner.pager.rows, isEmpty);
    });

    test('is told once to an owner that hears of it, who can renew at once, '
        'also when the next one has expired too', () async {
      final owner = _Owner.renewing();
      final pager = owner.pager;
      await owner.loadThree();
      pager.loadMore();
      await owner.settle(const SnapshotExpired());
      expect(owner.expirations, 1);
      expect(owner.captures.single.limit, 3);
      expect(pager.rows, ['a', 'b', 'c']);
      expect(pager.expired, isFalse);
      expect(pager.notice, SnapshotStaleness.fresh);

      await owner.grant(_token(8));
      await owner.settle(const SnapshotExpired());
      expect(owner.expirations, 2);
      expect([for (final c in owner.captures) c.limit], [3, 3]);
      await owner.grant(_token(9), const SnapshotPage(['n', 'a', 'b'], 3));
      expect(pager.rows, ['n', 'a', 'b']);
      expect(pager.hasMore, isTrue);
      expect(pager.snapshotEpoch, 0);
    });

    test('reads nothing more until its owner renews', () async {
      final owner = _Owner(onExpired: () {});
      await owner.loadThree();
      owner.pager.loadMore();
      await owner.settle(const SnapshotExpired());
      owner.pager
        ..loadMore()
        ..retry();
      expect(owner.fetches, hasLength(3));
      expect(owner.expirations, 1);
    });
  });
}

void _closeTests() {
  group('close', () {
    test('releases once and drops everything that arrives later', () async {
      final owner = _Owner();
      final pager = owner.pager..startOn(_token(5));
      await owner.answer(['a'], 1);
      pager.loadMore();
      final late = owner.fetches.last.answer;
      pager
        ..dispose()
        ..dispose();
      expect(owner.watches.single.hasListener, isFalse);
      expect(owner.rowWatches.single.changes.hasListener, isFalse);

      late.complete(const SnapshotPage(['late'], 2));
      await pumpEventQueue();
      pager
        ..loadMore()
        ..retry()
        ..refresh()
        ..renew();
      expect(pager.rows, ['a']);
      expect(owner.fetches, hasLength(2));
      expect(owner.captures, isEmpty);

      final withMore = _Owner()..pager.startOn(_token(5));
      await withMore.answer(['a'], 1);
      expect(withMore.pager.hasMore, isTrue);
      withMore.pager
        ..dispose()
        ..loadMore();
      expect(withMore.fetches, hasLength(1));

      final failed = _Owner()..pager.startOn(_token(5));
      await failed.fail();
      expect(failed.pager.failed, isTrue);
      failed.pager.dispose();
      expect(failed.pager.retry, returnsNormally);
      expect(failed.fetches, hasLength(1));
    });
  });
}

void _manyStepsTests() {
  test('whatever is pressed and in whatever order the answers come, the rows '
      'are the first ones of the snapshot they are said to be of, and in the '
      'end all of the last one', () async {
    for (var seed = 0; seed < 20; seed++) {
      final steps = _Steps(Random(seed));
      for (var n = 0; n < 120; n++) {
        await steps.next();
        steps.expectRowsOfOne('seed $seed, step $n');
      }
      await steps.finish();
      final last = steps.owner.captures.length;
      expect(steps.owner.pager.token, _token(last), reason: 'seed $seed');
      expect(steps.owner.pager.rows, steps.rowsOf(last), reason: 'seed $seed');
    }
  });
}

/// Presses and answers at random. The snapshot n is that of the n-th capture.
class _Steps {
  _Steps(this._random) {
    owner.pager.refresh();
  }

  final Random _random;
  final owner = _Owner.renewing();
  final _lengths = <int, int>{};

  List<String> rowsOf(int snapshot) => [
    for (var n = 0; n < _lengths[snapshot]!; n++) '$snapshot:$n',
  ];

  Future<void> next() async {
    final pager = owner.pager;
    switch (_random.nextInt(12)) {
      case 0:
        pager.refresh();
      case 1:
        pager.renew();
      case 2 || 3 || 4:
        pager.loadMore();
      case 5:
        pager.retry();
      case 6:
        _answerOne((answer) => answer.completeError(StateError('failed')));
      case 7:
        _answerOne(_expire);
      default:
        _answerOne(_answer);
    }
    await pumpEventQueue();
  }

  void expectRowsOfOne(String when) {
    final SnapshotPagingController(:token, :rows, :hasMore) = owner.pager;
    expect(rows == null, token == null, reason: when);
    if (token == null || rows == null) return;
    final all = rowsOf(token.boundaryLocalId);
    expect(rows, all.take(rows.length), reason: when);
    if (hasMore) expect(rows.length, lessThan(all.length), reason: when);
  }

  Future<void> finish() async {
    final pager = owner.pager;
    do {
      while (_out.isNotEmpty) {
        _answerOne(_answer);
        await pumpEventQueue();
      }
      pager.failed ? pager.retry() : pager.loadMore();
    } while (_out.isNotEmpty);
  }

  List<Completer<Object?>> get _out => [
    for (final capture in owner.captures)
      if (!capture.answer.isCompleted) capture.answer,
    for (final fetch in owner.fetches)
      if (!fetch.answer.isCompleted) fetch.answer,
  ];

  void _answerOne(void Function(Completer<Object?> answer) give) {
    final out = _out;
    if (out.isNotEmpty) give(out[_random.nextInt(out.length)]);
  }

  void _expire(Completer<Object?> answer) => answer is Completer<_Result>
      ? answer.complete(const SnapshotExpired())
      : _answer(answer);

  void _answer(Completer<Object?> answer) {
    for (final (index, capture) in owner.captures.indexed) {
      if (capture.answer != answer) continue;
      final snapshot = index + 1;
      _lengths[snapshot] = _random.nextInt(9);
      capture.answer.complete((
        _token(snapshot),
        _random.nextBool() ? _page(snapshot, 0, capture.limit) : null,
      ));
    }
    for (final (:token, :after, :limit, answer: fetch) in owner.fetches) {
      if (fetch != answer) continue;
      fetch.complete(_page(token.boundaryLocalId, after ?? 0, limit));
    }
  }

  /// The cursor of a page is how many rows are before the next one.
  _Result _page(int snapshot, int from, int limit) {
    final all = rowsOf(snapshot);
    final end = min(from + limit, all.length);
    return SnapshotPage(all.sublist(from, end), end < all.length ? end : null);
  }
}
