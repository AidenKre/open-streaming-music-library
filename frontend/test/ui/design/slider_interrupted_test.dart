import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/pressables.dart';
import 'slider_rig.dart';

void main() {
  _disabledPressTests();
  _busyTests();
  _removedTests();
}

void _disabledPressTests() {
  testWidgets('a press during which it was disabled for a moment moves '
      'nothing, and the next one does', (tester) async {
    final rig = SliderRig(tester);
    await rig.show();

    for (final part in [0.25, 0.75]) {
      final finger = await tester.startGesture(rig.at(0.25));
      await rig.show(enabled: false);
      await rig.show();
      await finger.moveTo(rig.at(part));
      await finger.up();
      await tester.pump();
      expect(rig.reports, isEmpty, reason: 'to $part');
    }

    await tester.tapAt(rig.at(0.25));
    expect(rig.reports, ['changed 0.25']);
  });
}

void _busyTests() {
  testWidgets('neither a key nor a second finger moves it while it is '
      'dragged', (tester) async {
    final rig = SliderRig(tester);
    await rig.show();
    await pressKey(tester, LogicalKeyboardKey.tab);
    final finger = await rig.dragTo(0.25);

    await pressKey(tester, LogicalKeyboardKey.arrowRight);
    await tester.tapAt(rig.at(0.9));
    expect(rig.ends, isEmpty);

    await finger.up();
    expect(rig.ends, ['changed 0.25']);
  });
}

void _removedTests() {
  testWidgets('a drag the system takes away after the slider is gone reports '
      'nothing', (tester) async {
    final rig = SliderRig(tester);
    await rig.show();
    final finger = await rig.dragTo(0.25);

    await showPressables(tester, const []);
    await finger.cancel();

    expect(rig.reports, contains('changing 0.25'));
    expect(rig.ends, isEmpty);
    expect(tester.takeException(), isNull);
  });
}
