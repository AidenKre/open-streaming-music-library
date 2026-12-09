import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/mixins/cursor_pagination_mixin.dart';

/// Minimal host that mixes in [CursorPaginationMixin] so the reactive window
/// can be driven directly, without a full ConsumerState/widget tree.
class _Host with CursorPaginationMixin<int> {
  _Host(this._watchPage);

  final Stream<List<int>> Function({required int limit}) _watchPage;

  @override
  bool mounted = true;

  @override
  final ScrollController scrollController = ScrollController();

  @override
  int get pageSize => 2;

  @override
  void setState(VoidCallback fn) => fn();

  @override
  Stream<List<int>> watchPage({required int limit}) => _watchPage(limit: limit);
}

/// Waits past the mixin's 150ms coalescing quiet window so a trailing-edge
/// delivery (an emission that landed mid-burst) has flushed.
Future<void> _pump(WidgetTester tester) =>
    tester.pump(const Duration(milliseconds: 200));

void main() {
  testWidgets('reactive window re-emits update the list with no refresh', (
    tester,
  ) async {
    final controller = StreamController<List<int>>.broadcast();
    addTearDown(controller.close);
    final host = _Host(
      ({required limit}) =>
          controller.stream.map((all) => all.take(limit).toList()),
    );
    addTearDown(host.disposePagination);
    addTearDown(host.scrollController.dispose);

    host.initPagination(); // subscribes with limit == pageSize (2)
    controller.add([1, 2]);
    await _pump(tester);
    expect(host.paginatedItems, [1, 2]);
    expect(host.hasMore, isTrue);

    // An underlying edit changes a row; the stream re-emits and the list
    // updates on its own — the core fix (no loadMore/refresh called).
    controller.add([1, 20]);
    await _pump(tester);
    expect(host.paginatedItems, [1, 20]);
  });

  testWidgets('loadMore grows the watched window by one page', (tester) async {
    final controller = StreamController<List<int>>.broadcast();
    addTearDown(controller.close);
    final host = _Host(
      ({required limit}) =>
          controller.stream.map((all) => all.take(limit).toList()),
    );
    addTearDown(host.disposePagination);
    addTearDown(host.scrollController.dispose);

    host.initPagination();
    controller.add([1, 2]);
    await _pump(tester);

    host.loadMore(); // limit -> 4, re-subscribes
    controller.add([1, 2, 3, 4, 5]);
    await _pump(tester);
    expect(host.paginatedItems, [1, 2, 3, 4]); // window of 4
    expect(host.hasMore, isTrue); // full window → maybe more
    expect(host.isLoading, isFalse);
  });

  testWidgets('a write burst coalesces into one rebuild on the latest window', (
    tester,
  ) async {
    final controller = StreamController<List<int>>.broadcast();
    addTearDown(controller.close);
    final host = _Host(
      ({required limit}) =>
          controller.stream.map((all) => all.take(limit).toList()),
    );
    addTearDown(host.disposePagination);
    addTearDown(host.scrollController.dispose);

    host.initPagination();
    controller.add([1, 2]);
    await tester.pump();
    // Leading edge: the first emission renders immediately.
    expect(host.paginatedItems, [1, 2]);

    // Burst inside the quiet window (a paging sync re-firing the query):
    // intermediate windows are held, not rendered...
    controller.add([9, 2]);
    controller.add([9, 9]);
    await tester.pump();
    expect(host.paginatedItems, [1, 2]);

    // ...and the trailing edge lands exactly on the latest rows.
    await _pump(tester);
    expect(host.paginatedItems, [9, 9]);

    // The trailing flush re-arms the quiet timer; let it lapse so no timer is
    // left pending when the test ends.
    await _pump(tester);
  });

  test('refresh cancels a stale quiet-timer so the new subscription delivers '
      'immediately', () async {
    final controller = StreamController<List<int>>.broadcast();
    addTearDown(controller.close);
    final host = _Host(
      ({required limit}) =>
          controller.stream.map((all) => all.take(limit).toList()),
    );
    addTearDown(host.disposePagination);
    addTearDown(host.scrollController.dispose);

    host.initPagination();
    controller.add([1, 2]);
    await Future<void>.delayed(Duration.zero);
    // Leading edge delivered; the 150ms quiet timer is now armed.
    expect(host.paginatedItems, [1, 2]);

    host.refresh(); // called while that timer is still running
    controller.add([5, 6]);
    await Future<void>.delayed(Duration.zero); // deliberately not out to 150ms

    expect(host.paginatedItems, [5, 6]);
  });

  testWidgets('refresh resets the window to the first page', (tester) async {
    final controller = StreamController<List<int>>.broadcast();
    addTearDown(controller.close);
    final host = _Host(
      ({required limit}) =>
          controller.stream.map((all) => all.take(limit).toList()),
    );
    addTearDown(host.disposePagination);
    addTearDown(host.scrollController.dispose);

    host.initPagination();
    controller.add([1, 2]);
    await _pump(tester);
    host.loadMore();
    controller.add([1, 2, 3, 4]);
    await _pump(tester);
    expect(host.paginatedItems, hasLength(4));

    host.refresh(); // window back to pageSize (2)
    controller.add([1, 2, 3, 4]);
    await _pump(tester);
    expect(host.paginatedItems, [1, 2]);
  });

  testWidgets(
    'refresh clears the previous filter\'s items before the new stream '
    'emits',
    (tester) async {
      final controller = StreamController<List<int>>.broadcast();
      addTearDown(controller.close);
      final host = _Host(
        ({required limit}) =>
            controller.stream.map((all) => all.take(limit).toList()),
      );
      addTearDown(host.disposePagination);
      addTearDown(host.scrollController.dispose);

      host.initPagination();
      controller.add([1, 2]);
      await _pump(tester);
      expect(host.paginatedItems, [1, 2]);

      // A query-parameter change (e.g. offline mode flipping) calls refresh()
      // and the new stream's first emission hasn't landed yet — the grid must
      // not still be showing the previous filter's rows in that window.
      host.refresh();
      expect(
        host.paginatedItems,
        isEmpty,
        reason:
            'stale rows from before refresh() were still visible until '
            'the new reactive window emitted',
      );
      expect(host.hasMore, isTrue);
    },
  );

  // Fake clock (testWidgets): the 150ms quiet timer is advanced exactly,
  // never waited out in real time.
  group('suspendPagination', () {
    late StreamController<List<int>> controller;
    late _Host host;
    late int watchCalls;

    setUp(() {
      controller = StreamController<List<int>>.broadcast();
      watchCalls = 0;
      host = _Host(({required limit}) {
        watchCalls++;
        return controller.stream.map((all) => all.take(limit).toList());
      });
    });

    tearDown(() async {
      host.disposePagination();
      host.scrollController.dispose();
      await controller.close();
    });

    /// Past the 150ms quiet window, so any trailing delivery has flushed.
    Future<void> pastQuiet(WidgetTester tester) =>
        tester.pump(const Duration(milliseconds: 151));

    testWidgets('stops delivering window emissions', (tester) async {
      host.initPagination();
      controller.add([1, 2]);
      await pastQuiet(tester);
      expect(host.isPaginationSuspended, isFalse);

      host.suspendPagination();
      expect(host.isPaginationSuspended, isTrue);
      // A DB write underneath search mode must not touch the dormant list.
      controller.add([7, 8]);
      await pastQuiet(tester);
      expect(host.paginatedItems, [1, 2]);
    });

    testWidgets('drops a trailing emission held by the quiet timer', (
      tester,
    ) async {
      host.initPagination();
      controller.add([1, 2]);
      await tester.pump(); // leading edge delivered, quiet timer armed
      controller.add([3, 4]); // held for the trailing edge
      await tester.pump();
      expect(host.paginatedItems, [1, 2]);

      host.suspendPagination();
      await pastQuiet(tester);
      expect(host.paginatedItems, [1, 2]);
    });

    testWidgets('makes loadMore (the scroll listener\'s only action) a '
        'no-op', (tester) async {
      host.initPagination();
      controller.add([1, 2]);
      await pastQuiet(tester);
      final callsBefore = watchCalls;

      host.suspendPagination();
      host.loadMore();
      host.loadMore();
      expect(watchCalls, callsBefore);
      expect(host.isLoading, isFalse);
    });

    testWidgets('clears a load-more that was in flight', (tester) async {
      host.initPagination();
      controller.add([1, 2]);
      await pastQuiet(tester);
      host.loadMore();
      expect(host.isLoading, isTrue);

      host.suspendPagination();
      expect(host.isLoading, isFalse);
      controller.add([1, 2, 3, 4]); // the grown window lands too late
      await pastQuiet(tester);
      expect(host.paginatedItems, [1, 2]);
    });

    testWidgets('suspending twice is harmless; one resume wakes it', (
      tester,
    ) async {
      host.initPagination();
      controller.add([1, 2]);
      await pastQuiet(tester);
      host.suspendPagination();
      host.suspendPagination();
      expect(host.isPaginationSuspended, isTrue);

      host.resumePagination();
      expect(host.isPaginationSuspended, isFalse);
      controller.add([3, 4]);
      await pastQuiet(tester);
      expect(host.paginatedItems, [3, 4]);
    });

    testWidgets('resume restarts from the first page', (tester) async {
      host.initPagination();
      controller.add([1, 2]);
      await pastQuiet(tester);
      host.loadMore();
      controller.add([1, 2, 3, 4]);
      await pastQuiet(tester);

      host.suspendPagination();
      host.resumePagination();
      expect(host.isPaginationSuspended, isFalse);
      expect(host.paginatedItems, isEmpty, reason: 'old rows cleared');
      controller.add([5, 6, 7]);
      await pastQuiet(tester);
      expect(host.paginatedItems, [5, 6], reason: 'window reset to pageSize');

      // And growth works again after resuming.
      host.loadMore();
      controller.add([5, 6, 7]);
      await pastQuiet(tester);
      expect(host.paginatedItems, [5, 6, 7]);
      expect(host.hasMore, isFalse, reason: 'short window = last page');
    });

    testWidgets('a window of exactly one page needs one more grow to learn '
        'it is the last', (tester) async {
      host.initPagination();
      controller.add([1, 2]);
      await pastQuiet(tester);
      expect(host.hasMore, isTrue);
      host.loadMore();
      controller.add([1, 2]);
      await pastQuiet(tester);
      expect(host.paginatedItems, [1, 2]);
      expect(host.hasMore, isFalse);
      final calls = watchCalls;
      host.loadMore();
      expect(watchCalls, calls, reason: 'no subscribe past the last page');
    });

    testWidgets('refresh while suspended is a no-op: whatever replaced the '
        'list stays in charge', (tester) async {
      host.initPagination();
      controller.add([1, 2]);
      await pastQuiet(tester);
      host.suspendPagination();
      final calls = watchCalls;

      // e.g. an offline listener that doesn't know about search mode.
      host.refresh();
      expect(host.isPaginationSuspended, isTrue);
      expect(watchCalls, calls, reason: 'no re-subscribe while suspended');
      controller.add([7, 8]);
      await pastQuiet(tester);
      expect(host.paginatedItems, [1, 2], reason: 'dormant rows untouched');

      // Resuming picks up whatever the parameters became meanwhile.
      host.resumePagination();
      expect(watchCalls, calls + 1);
      controller.add([7, 8]);
      await pastQuiet(tester);
      expect(host.paginatedItems, [7, 8]);
    });

    testWidgets('resume without a suspend is a no-op', (tester) async {
      host.initPagination();
      controller.add([1, 2]);
      await pastQuiet(tester);
      final calls = watchCalls;

      host.resumePagination();
      expect(watchCalls, calls);
      expect(host.paginatedItems, [1, 2]);
    });
  });

  // A filter that narrows the list leaves a deep offset past the new first
  // page; clamping it fires no scroll notification, so without the reset the
  // user is stranded at a load-more spinner that never loads.
  group('restart scrolls back to the top', () {
    late StreamController<List<int>> controller;
    late _Host host;

    setUp(() {
      controller = StreamController<List<int>>.broadcast();
      host = _Host(
        ({required limit}) =>
            controller.stream.map((all) => all.take(limit).toList()),
      );
    });

    tearDown(() async {
      host.disposePagination();
      host.scrollController.dispose();
      await controller.close();
    });

    Future<void> mountScrolledDeep(WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: ListView.builder(
            controller: host.scrollController,
            itemCount: 200,
            itemBuilder: (_, i) => SizedBox(height: 50, child: Text('$i')),
          ),
        ),
      );
      host.scrollController.jumpTo(5000);
      await tester.pump();
      expect(host.scrollController.offset, 5000);
    }

    testWidgets('on refresh', (tester) async {
      host.initPagination();
      await mountScrolledDeep(tester);
      host.refresh();
      expect(host.scrollController.offset, 0);
      expect(host.paginatedItems, isEmpty);
    });

    testWidgets('on resume', (tester) async {
      host.initPagination();
      await mountScrolledDeep(tester);
      host.suspendPagination();
      host.resumePagination();
      expect(host.scrollController.offset, 0);
    });
  });
}
