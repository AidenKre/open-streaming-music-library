import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/overlapping_column.dart';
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
  testWidgets('the foot of a part reaches into the next one and takes the '
      'press there, and the part stays in its place', (tester) async {
    const part = ValueKey('part');
    const next = ValueKey('next');
    final pressed = <Key>[];
    Widget pressable(Key key, double height) => GestureDetector(
      behavior: .opaque,
      onTap: () => pressed.add(key),
      child: SizedBox(key: key, height: height),
    );
    await tester.pumpWidget(
      Directionality(
        textDirection: .ltr,
        child: Align(
          alignment: .topLeft,
          child: SizedBox(
            width: 100,
            child: OverlappingColumn(
              overlaps: const [20, 7],
              children: [pressable(part, 80), pressable(next, 40)],
            ),
          ),
        ),
      ),
    );
    expect(
      tester.getRect(find.byKey(part)),
      const Rect.fromLTWH(0, 0, 100, 80),
    );
    expect(tester.getTopLeft(find.byKey(next)).dy, 60);
    // The last part reaches into nothing.
    expect(tester.getSize(find.byType(OverlappingColumn)).height, 100);

    await tester.tapAt(const Offset(50, 75));
    await tester.tapAt(const Offset(50, 85));
    expect(pressed, [part, next]);
  });
}

void main() {
  _nearEndTests();
  _overlapTests();
}
