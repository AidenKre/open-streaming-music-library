import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/browse/paged_window.dart';

void main() {
  testWidgets('more rows are asked for only after an answer: not before the '
      'first, while a failed read is repeated, or after a restart', (
    tester,
  ) async {
    final windows = <StreamController<List<int>>>[];
    final limits = <int>[];
    final window = PagedWindow<int>(
      pageSize: 2,
      watch: ({required limit}) {
        limits.add(limit);
        final rows = StreamController<List<int>>();
        windows.add(rows);
        return rows.stream;
      },
    );
    addTearDown(window.dispose);
    Future<void> answer(List<int> rows) async {
      windows.last.add(rows);
      await tester.pump(const Duration(milliseconds: 200));
    }

    window
      ..start()
      ..loadMore();
    expect(limits, [2]);
    await answer([1, 2]);
    window.loadMore();
    expect(limits, [2, 4]);

    windows.last.addError(StateError('x'));
    await tester.pump();
    window
      ..retry()
      ..loadMore();
    expect(limits, [2, 4, 4]);
    await answer([1, 2, 3, 4]);
    window.loadMore();
    expect(limits, [2, 4, 4, 6]);

    window
      ..refresh()
      ..loadMore();
    expect(limits, [2, 4, 4, 6, 2]);
    await answer([1, 2]);
    window.loadMore();
    expect(limits, [2, 4, 4, 6, 2, 4]);
  });
}
