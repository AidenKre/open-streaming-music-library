import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/tick_box.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/pressables.dart';
import '../../helpers/typed_parts.dart';

final _box = find.byType(TickBox);

void main() {
  _lookTests();
  _pressTests();
  _sizeTests();
}

void _lookTests() {
  for (final look in TickBoxLook.values) {
    final (:characters, :ink, :isTicked, :canBePicked) = switch (look) {
      .ticked => (
        characters: '[√]',
        ink: OsmlColor.firstInk,
        isTicked: true,
        canBePicked: true,
      ),
      .empty => (
        characters: '[]',
        ink: OsmlColor.textMuted,
        isTicked: false,
        canBePicked: true,
      ),
      .unpickable => (
        characters: '[-]',
        ink: OsmlColor.textMuted,
        isTicked: false,
        canBePicked: false,
      ),
    };
    testWidgets('a box that is ${look.name} is drawn and spoken as such', (
      tester,
    ) async {
      await showPressables(tester, [
        TickBox(look: look, label: 'Night Drive', onTap: () {}),
      ]);

      expect(typedIn(tester, _box), characters);
      final style = textStylesIn(tester, _box).single;
      expect(style.color, OsmlTokens.dark.color(ink));
      expect(style.fontWeight!.value, isTicked ? 800 : lessThan(600));
      expect(spokenLabels(tester), ['Night Drive']);
      expect(
        spokenNode('Night Drive'),
        isSemantics(
          hasCheckedState: true,
          isChecked: isTicked,
          hasEnabledState: true,
          isEnabled: canBePicked,
          hasTapAction: canBePicked,
        ),
      );
    });
  }
}

void _pressTests() {
  testWidgets('a box reports a press by finger, key and screen reader, one '
      'that cannot be picked reports none and is passed over', (tester) async {
    final presses = <String>[];
    TickBox box(String label, TickBoxLook look) => TickBox(
      key: ValueKey(label),
      look: look,
      label: label,
      onTap: () => presses.add(label),
    );
    await showPressables(tester, [
      box('Salt Line', .empty),
      box('Soft Moon', .unpickable),
      box('Night Drive', .ticked),
    ]);

    await tester.tap(named('Salt Line'));
    await tester.tap(named('Soft Moon'));
    await tester.tap(named('Night Drive'));
    expect(presses, ['Salt Line', 'Night Drive']);

    presses.clear();
    for (var i = 0; i < 2; i++) {
      await pressKey(tester, LogicalKeyboardKey.tab);
      await pressKey(tester, LogicalKeyboardKey.space);
    }
    expect(presses, ['Salt Line', 'Night Drive']);

    presses.clear();
    tester.semantics.tap(find.semantics.byLabel('Night Drive'));
    expect(presses, ['Night Drive']);
  });
}

void _sizeTests() {
  testWidgets('a box is typed larger with the text, up to 130%', (
    tester,
  ) async {
    final sizes = <double, List<Size>>{};
    for (final scale in [1.0, 1.3, 2.0]) {
      setTextScale(tester, scale);
      await showPressables(tester, [
        TickBox(look: .ticked, label: 'Night Drive', onTap: () {}),
      ]);
      sizes[scale] = textSizesIn(tester, _box);
    }

    expect(sizes[1.3]!.first.width, greaterThan(sizes[1.0]!.first.width));
    expect(sizes[2.0], sizes[1.3]);
  });
}
