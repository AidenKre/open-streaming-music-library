// What a window keeps of its first answers while it is read again.
import 'dart:async';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/browse/paged_window.dart';

/// A window over the rows 1 to [total], whose reads the test answers.
class _Rig {
  _Rig(this.tester, {required this.total, required int pageSize}) {
    window = PagedWindow<int>(
      pageSize: pageSize,
      watch: ({required limit}) {
        limits.add(limit);
        return (_read = StreamController<List<int>>()).stream;
      },
    );
    addTearDown(window.dispose);
  }

  final WidgetTester tester;
  int total;
  late final PagedWindow<int> window;

  /// How many rows each read asked for.
  final limits = <int>[];
  late StreamController<List<int>> _read;

  /// The open read gives its rows, and the pause after an answer passes.
  Future<void> answer() async {
    _read.add([for (var n = 1; n <= min(total, limits.last); n++) n]);
    await tester.pump(const Duration(milliseconds: 200));
  }

  Future<void> fail() async {
    _read.addError(StateError('disk'));
    await tester.pump(const Duration(milliseconds: 200));
  }
}

/// A page that asks for more as the lists do: once when the row that asks
/// begins to, in the frame after the window has changed.
class _AskingPage {
  _AskingPage(this._window) {
    _window.addListener(() {
      final PagedWindow(:items, :hasMore) = _window;
      final asking = hasMore && items.isNotEmpty ? items.last : null;
      if (asking != null && asking != _asking) _isToAsk = true;
      _asking = asking;
    });
  }

  final PagedWindow<int> _window;
  int? _asking;
  bool _isToAsk = false;

  void frame() {
    if (!_isToAsk) return;
    _isToAsk = false;
    _window.loadMore();
  }
}

void main() {
  _knownEmptyTests();
  _heldAnswerTests();
  _lateAnswerTests();
  _everyOrderTests();
}

void _knownEmptyTests() {
  testWidgets('a list that was read as empty stays known as that while a later '
      'read fails and is repeated, until the list starts again', (
    tester,
  ) async {
    final rig = _Rig(tester, total: 0, pageSize: 2);
    final window = rig.window..start();
    void expectKnown({required bool failed}) {
      expect(
        (window.failed, window.failedEmpty, window.loadedEmpty),
        (failed, false, true),
      );
      expect(window.rows.hasFirstRows, isTrue);
    }

    await rig.answer();
    await rig.fail();
    expectKnown(failed: true);
    window.retry();
    expectKnown(failed: false);
    await rig.fail();
    expectKnown(failed: true);

    window.refresh();
    expect((window.failedEmpty, window.loadedEmpty), (false, false));
    await rig.fail();
    expect((window.failedEmpty, window.loadedEmpty), (true, false));
    expect(window.rows.hasFirstRows, isFalse);
  });
}

void _heldAnswerTests() {
  testWidgets('a failed read is told also when an earlier answer was still '
      'held back, whose rows are shown', (tester) async {
    for (final (first, held) in const [
      (<int>[], <int>[]),
      ([1], [1, 2]),
    ]) {
      final rig = _Rig(tester, total: 0, pageSize: 5);
      final window = rig.window..start();
      for (final rows in [first, held]) {
        rig._read.add(rows);
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(window.items, first);
      rig._read.addError(StateError('disk'));

      for (final wait in const [0, 200]) {
        await tester.pump(Duration(milliseconds: wait));
        expect(window.items, held);
        expect((window.failed, window.hasMore), (true, false));
        expect(window.loadedEmpty, held.isEmpty);
      }
    }
  });
}

void _lateAnswerTests() {
  testWidgets('more rows that are asked for while a failed read of the first '
      '50 is repeated are read once those have come', (tester) async {
    final rig = _Rig(tester, total: 60, pageSize: 50);
    final window = rig.window..start();
    await rig.answer();
    await rig.fail();
    window
      ..retry()
      ..loadMore()
      ..loadMore();
    expect(rig.limits, [50, 50]);
    await rig.answer();
    expect(rig.limits, [50, 50, 100]);
    await rig.answer();
    expect(window.items, hasLength(60));
    expect(window.hasMore, isFalse);
    expect(rig.limits, [50, 50, 100]);
    await _expectNoneBeyond(tester);
  });
}

/// A repeated read that a restart ends, that brings more rows itself or that
/// finds the end is not followed by one that nobody has asked for.
Future<void> _expectNoneBeyond(WidgetTester tester) async {
  final rig = _Rig(tester, total: 9, pageSize: 2);
  final window = rig.window..start();
  Future<void> failThenAsk() async {
    await rig.fail();
    window
      ..retry()
      ..loadMore();
  }

  await rig.answer();
  await failThenAsk();
  window.refresh();
  await rig.answer();
  expect(rig.limits, [2, 2, 2]);

  window.loadMore();
  await failThenAsk();
  await rig.answer();
  expect(rig.limits.skip(3), [4, 4]);

  await failThenAsk();
  rig.total = 3;
  await rig.answer();
  // The list grows again by itself, which nobody has asked more rows of.
  rig.total = 9;
  await rig.answer();
  expect(rig.limits.skip(5), [4]);
}

void _everyOrderTests() {
  testWidgets('whatever order answers, failures, retries and frames come in, a '
      'page that asks once for each end of its rows gets them all, a page at a '
      'time', (tester) async {
    for (var seed = 0; seed < 60; seed++) {
      final random = Random(seed);
      final rig = _Rig(tester, total: 11, pageSize: 2);
      final page = _AskingPage(rig.window);
      rig.window.start();
      final moves = <(String, FutureOr<void> Function())>[
        for (final (count, move)
            in <(int, (String, FutureOr<void> Function()))>[
              (5, ('answer', rig.answer)),
              (2, ('fail', rig.fail)),
              (3, ('retry', rig.window.retry)),
              (4, ('frame', page.frame)),
              (1, ('restart', rig.window.refresh)),
            ])
          for (var n = 0; n < count; n++) move,
      ];
      final steps = <String>[];
      for (var step = 0; step < 40; step++) {
        final (name, run) = moves[random.nextInt(moves.length)];
        steps.add(name);
        await run();
      }
      for (var turn = 0; turn < 12; turn++) {
        if (rig.window.failed) rig.window.retry();
        await rig.answer();
        page.frame();
      }
      expect(rig.window.items, hasLength(11), reason: '$seed: $steps');
      expect(rig.window.hasMore, isFalse, reason: '$seed: $steps');
      expect(rig.limits.reduce(max), 12, reason: '$seed: $steps');
    }
  });
}
