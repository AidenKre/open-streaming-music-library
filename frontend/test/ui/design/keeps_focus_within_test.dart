import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/keeps_focus_within.dart';

import '../../helpers/osml_app.dart';
import '../../helpers/pressables.dart';

void main() {
  _lossTests();
  _nestedTests();
  _tabTests();
}

final _presses = <String>[];

Widget _button(String label, {bool enabled = true}) => Button(
  key: ValueKey(label),
  label: label,
  enabled: enabled,
  onTap: () => _presses.add(label),
);

/// Shows 'Outside' above a [KeepsFocusWithin] around [inside].
Future<void> _show(WidgetTester tester, List<Widget> inside) async {
  await tester.pumpWidget(
    osmlApp(
      .dark,
      Column(
        children: [
          _button('Outside'),
          KeepsFocusWithin(child: Column(children: inside)),
        ],
      ),
    ),
  );
  await tester.pump();
}

/// The buttons that Enter presses, each after so many [tabs].
Future<List<String>> _pressedAfter(WidgetTester tester, List<int> tabs) async {
  _presses.clear();
  for (final count in tabs) {
    for (var i = 0; i < count; i++) {
      await pressKey(tester, LogicalKeyboardKey.tab);
    }
    await pressKey(tester, LogicalKeyboardKey.enter);
  }
  return [..._presses];
}

void _lossTests() {
  for (final (what, last) in [
    ('goes', <Widget>[]),
    ('is turned off', [_button('Last', enabled: false)]),
  ]) {
    testWidgets('when the focused button $what, Enter presses neither the one '
        'inside nor the one outside that had the focus before', (tester) async {
      await _show(tester, [_button('First'), _button('Last')]);
      expect(await _pressedAfter(tester, [1, 1, 1]), [
        'Outside',
        'First',
        'Last',
      ]);

      await _show(tester, [_button('First'), ...last]);
      expect(await _pressedAfter(tester, [0, 0]), isEmpty);
    });
  }
}

void _nestedTests() {
  testWidgets('when a part that keeps the focus goes with its button, the one '
      'around it has the focus', (tester) async {
    final last = KeepsFocusWithin(
      key: const ValueKey('part'),
      child: _button('Last'),
    );
    await _show(tester, [_button('First'), last]);
    expect(await _pressedAfter(tester, [2, 1]), ['First', 'Last']);

    await _show(tester, [_button('First')]);
    expect(await _pressedAfter(tester, [0]), isEmpty);
  });
}

void _tabTests() {
  testWidgets('Tab goes from button to button, and after the focused one went '
      'to one that is left inside', (tester) async {
    await _show(tester, [_button('First'), _button('Last')]);
    expect(await _pressedAfter(tester, [1, 1]), ['Outside', 'First']);

    await _show(tester, [_button('Last')]);
    expect(await _pressedAfter(tester, [1]), ['Last']);
  });
}
