import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/navigation.dart';

import '../../helpers/app_fonts.dart';
import 'app_frame_stage.dart';

/// A frame with every bar on a phone, and nothing open above it.
Future<FrameStage> _showFrame(WidgetTester tester) async {
  setWindow(tester, const Size(390, 844));
  final stage = FrameStage(tester, banners: [40])
    ..showsTopBar = true
    ..tab = .library;
  await stage.show();
  return stage;
}

void main() {
  setUpAll(loadAppFonts);

  _pressTests();
  _coverTests();
  _leaveTests();
}

void _pressTests() {
  testWidgets('the buttons of the mini player work while a sheet is open and '
      'leave it open; a tap that opens the player closes it first', (
    tester,
  ) async {
    final stage = await _showFrame(tester);
    expect(await stage.press('track'), ['open player']);
    await stage.openSheet();

    expect(await stage.press('pause'), ['pause']);
    expect(await stage.press('pause'), ['pause']);
    expect(await stage.press('track'), ['cancel', 'open player']);
    expect(await stage.press('track'), ['open player'], reason: 'it is closed');
  });

  testWidgets('a press on a tab cancels the open sheet and then selects the '
      'tab, also the shown one', (tester) async {
    final stage = await _showFrame(tester);

    for (final tab in ShellTab.values) {
      await stage.openSheet();
      expect(await stage.pressTab(tab), ['cancel', 'tab ${tab.name}']);
      expect(await stage.pressTab(tab), ['tab ${tab.name}']);
    }
  });

  testWidgets('while a sheet may not be left, a tab and a tap that opens the '
      'player do nothing more than ask it', (tester) async {
    final stage = await _showFrame(tester);
    var mayBeLeft = false;
    await stage.openSheet(mayBeLeft: () => mayBeLeft);

    expect(await stage.pressTab(.search), ['cancel']);
    expect(await stage.press('track'), ['cancel']);
    expect(await stage.press('pause'), ['pause']);

    mayBeLeft = true;
    expect(await stage.pressTab(.search), ['cancel', 'tab search']);
  });
}

void _coverTests() {
  testWidgets('a sheet covers the top bar, the page and the banners, but not '
      'the bar of the page or the tabs', (tester) async {
    final stage = await _showFrame(tester);
    stage.selectBar.value = 60;
    await tester.pumpAndSettle();
    const covered = ['settings', 'bell', 'play', 'dismiss 0'];

    final sheet = await stage.openSheet();
    for (final name in covered) {
      expect(await stage.press(name), isEmpty, reason: name);
    }
    expect(await stage.press('add'), ['add']);

    sheet.leave();
    await tester.pumpAndSettle();
    for (final name in covered) {
      expect(await stage.press(name), [name]);
    }
    expect(stage.pagesMade, 1);
  });
}

void _leaveTests() {
  testWidgets('a sheet goes with the frame, without being asked', (
    tester,
  ) async {
    final stage = await _showFrame(tester);
    await stage.openSheet(mayBeLeft: () => false);

    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();

    expect(stage.heard, ['remove']);
  });
}
