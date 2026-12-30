import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/pressable.dart';

import '../../helpers/mouse.dart';
import '../../helpers/pressables.dart';

/// Where a long press and a right-click of a [Pressable] were.
void main() => _placeTests();

void _placeTests() {
  testWidgets('a long press and a right-click give where in the window the '
      'pointer was, and a key and a screen reader give no place', (
    tester,
  ) async {
    final longPresses = <Offset?>[];
    final rightClicks = <Offset?>[];
    await showPressables(tester, [
      Pressable(
        key: const ValueKey('row'),
        onTap: () {},
        onLongPress: longPresses.add,
        onRightClick: rightClicks.add,
        builder: (_, _) => const SizedBox(width: 300, height: 60),
      ),
    ]);
    final place = targetOf(tester, 'row').topLeft + const Offset(220, 13);

    await tester.longPressAt(place);
    await rightClickAt(tester, place);
    expect(longPresses, [place]);
    expect(rightClicks, [place]);

    tester.semantics.longPress(
      find.semantics.byPredicate(
        (node) => node.getSemanticsData().hasAction(SemanticsAction.longPress),
      ),
    );
    await pressKey(tester, LogicalKeyboardKey.tab);
    await pressKey(tester, LogicalKeyboardKey.contextMenu);
    await pressShiftF10(tester);
    expect(longPresses, [place, null]);
    expect(rightClicks, [place, null, null]);
  });
}
