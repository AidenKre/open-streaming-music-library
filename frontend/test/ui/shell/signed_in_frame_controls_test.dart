import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/frame_parts.dart';
import '../../helpers/pump_app.dart';
import 'signed_in_stage.dart';

late SignedInStage _stage;

/// The controls in the bars of the signed-in frame can be reached and named.
void main() {
  _stage = SignedInStage();
  _targetTests();
  _semanticsTests();
  _keyboardTests();
}

void _targetTests() {
  testWidgets('the buttons of the top bar are at its right end, each at least '
      '48 by 48', (tester) async {
    await _stage.show(tester);
    for (final name in ['Downloads', 'Uploads', 'Settings']) {
      final size = tester.getSize(find.byTooltip(name));
      expect(size.width, greaterThanOrEqualTo(48), reason: name);
      expect(size.height, greaterThanOrEqualTo(48), reason: name);
    }
    final settings = tester.getRect(find.byTooltip('Settings'));
    expect(phoneWindow.width - settings.right, lessThanOrEqualTo(16));
    await teardownTree(tester);
  });
}

void _semanticsTests() {
  testWidgets('a screen reader finds the buttons of the top bar and the tabs '
      'by name', (tester) async {
    final handle = tester.ensureSemantics();
    await _stage.show(tester);
    expect(find.bySemanticsLabel('Settings'), findsOneWidget);
    expect(find.bySemanticsLabel('Downloads'), findsOneWidget);
    for (final name in ['Home', 'Library', 'Search', 'Queue']) {
      expect(find.bySemanticsLabel(RegExp(name)), findsWidgets, reason: name);
    }
    handle.dispose();
    await teardownTree(tester);
  });
}

void _keyboardTests() {
  testWidgets('the Tab key reaches the buttons of the top bar and every tab', (
    tester,
  ) async {
    await _stage.show(tester);
    final places = {
      for (final name in ['Downloads', 'Settings'])
        name: tester.getCenter(find.byTooltip(name)),
      for (final name in ['Home', 'Library', 'Search', 'Queue'])
        name: tester.getCenter(frameTab(name)),
    };
    final reached = <String>{};
    for (var i = 0; i < 60; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      final focused = FocusManager.instance.primaryFocus;
      if (focused == null || focused is FocusScopeNode) continue;
      reached.addAll([
        for (final MapEntry(:key, :value) in places.entries)
          if (focused.rect.contains(value)) key,
      ]);
    }
    expect(reached, places.keys.toSet());
    await teardownTree(tester);
  });
}
