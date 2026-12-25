import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/pulled_up.dart';
import 'package:frontend/ui/design/rows_with_kept_focus.dart';

Widget _list(int count, {VoidCallback? onNearEnd}) => Directionality(
  textDirection: .ltr,
  child: CustomScrollView(
    scrollCacheExtent: const ScrollCacheExtent.pixels(0),
    slivers: [
      rowsWithKeptFocus(
        [for (var row = 0; row < count; row++) row],
        keyOf: ValueKey<int>.new,
        rowOf: (_) => const SizedBox(height: 60),
        onNearEnd: onNearEnd,
      ),
    ],
  ),
);

void _nearEndTests() {
  testWidgets('a long list asks for more once near its end, and again near '
      'that of the longer one', (tester) async {
    var asked = 0;
    void ask() => asked++;
    await tester.pumpWidget(_list(40, onNearEnd: ask));
    expect(asked, 0);

    final position = tester
        .state<ScrollableState>(find.byType(Scrollable))
        .position;
    position.jumpTo(position.maxScrollExtent - 90);
    await tester.pump();
    position.jumpTo(position.maxScrollExtent - 60);
    await tester.pump();
    expect(asked, 1);

    await tester.pumpWidget(_list(80, onNearEnd: ask));
    expect(asked, 1);
    // The list learns how long it is now when it is scrolled.
    position.jumpTo(position.maxScrollExtent);
    await tester.pump();
    position.jumpTo(position.maxScrollExtent - 60);
    await tester.pump();
    expect(asked, 2);
  });

  testWidgets('a short list asks at once, where more may follow', (
    tester,
  ) async {
    var asked = 0;
    await tester.pumpWidget(_list(3));
    await tester.pumpWidget(_list(3, onNearEnd: () => asked++));
    await tester.pump();
    expect(asked, 1);
  });
}

void _overlapTests() {
  testWidgets('the foot of a part reaches into the next one, and the part '
      'stays in its place', (tester) async {
    const part = ValueKey('part');
    const next = ValueKey('next');
    await tester.pumpWidget(
      const Directionality(
        textDirection: .ltr,
        child: Align(
          alignment: .topLeft,
          child: Column(
            mainAxisSize: .min,
            children: [
              FootOverNext(
                by: 20,
                child: SizedBox(key: part, width: 100, height: 80),
              ),
              SizedBox(key: next, width: 100, height: 40),
            ],
          ),
        ),
      ),
    );
    expect(
      tester.getRect(find.byKey(part)),
      const Rect.fromLTWH(0, 0, 100, 80),
    );
    expect(tester.getTopLeft(find.byKey(next)).dy, 60);
  });
}

void main() {
  _nearEndTests();
  _overlapTests();
}
