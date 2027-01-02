import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/rows_with_kept_focus.dart';

void main() {
  _nearEndTests();
}

const _rowHeight = 60.0;

/// Shows [count] rows in the 600 pixels of the window, ten at a time.
Future<void> _show(
  WidgetTester tester,
  int count, {
  required VoidCallback? onNearEnd,
}) async {
  await tester.pumpWidget(
    Directionality(
      textDirection: .ltr,
      child: CustomScrollView(
        scrollCacheExtent: const .pixels(0),
        slivers: [
          rowsWithKeptFocus(
            [for (var row = 0; row < count; row++) row],
            keyOf: ValueKey.new,
            rowOf: (row) => SizedBox(height: _rowHeight, child: Text('$row')),
            onNearEnd: onNearEnd,
          ),
        ],
      ),
    ),
  );
  await tester.pump();
}

void _nearEndTests() {
  testWidgets('more rows are asked for once, when the tenth before the end '
      'is built', (tester) async {
    var asked = 0;
    await _show(tester, 40, onNearEnd: () => asked++);
    final position = tester.state<ScrollableState>(find.byType(Scrollable));
    Future<void> showUpTo(int row) async {
      position.position.jumpTo((row + 1) * _rowHeight - 600);
      await tester.pump();
      await tester.pump();
    }

    await showUpTo(29);
    expect(asked, 0);
    await showUpTo(30);
    expect(asked, 1);
    await showUpTo(39);
    expect(asked, 1);
  });

  testWidgets('a list shorter than that asks at once, and an empty one does '
      'not', (tester) async {
    for (final (count, times) in [(3, 1), (0, 0)]) {
      var asked = 0;
      await tester.pumpWidget(const SizedBox());
      await _show(tester, count, onNearEnd: () => asked++);
      expect(asked, times, reason: '$count rows');
    }
  });

  testWidgets('a list that may go on again asks then', (tester) async {
    var asked = 0;
    await _show(tester, 3, onNearEnd: null);
    await _show(tester, 3, onNearEnd: () => asked++);
    expect(asked, 1);
  });
}
