import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/panel_area.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/typed_parts.dart';
import 'app_frame_stage.dart';

const _phone = Size(390, 844);
const _desktop = Size(1280, 800);

const _tabs = ['Home', 'Library', 'Search', 'Queue'];
const _phonePlayer = ['track', 'pause'];
const _desktopPlayer = ['track', 'pause', 'Now playing', 'Queue'];

void main() {
  setUpAll(loadAppFonts);

  _screenReaderTests();
  _focusTests();
  _buildTests();
}

Future<FrameStage> _showFrame(WidgetTester tester, Size window) async {
  setWindow(tester, window);
  final stage = FrameStage(tester);
  await stage.show();
  return stage;
}

/// Closes the top panel.
Future<void> _goBack(WidgetTester tester) async {
  await tester.binding.handlePopRoute();
  await tester.pumpAndSettle();
}

void _screenReaderTests() {
  testWidgets('while a sheet from the bottom is open a screen reader finds the '
      'sheet and the tabs and nothing of the player or the bar of a page, and '
      'when it has closed it finds them again', (tester) async {
    for (final (window, player, tabs) in [
      (_phone, _phonePlayer, _tabs),
      (_desktop, _desktopPlayer, <String>[]),
    ]) {
      final stage = await _showFrame(tester, window);
      expect(spokenLabels(tester), containsAllInOrder([...player, ...tabs]));

      await stage.showPanelAt(.bottom);
      expect(_spokenNames(tester), {'done', ...tabs}, reason: '$window');

      stage.selectBar.value = 60;
      await tester.pumpAndSettle();
      expect(_spokenNames(tester), {'done', ...tabs}, reason: '$window');

      await _goBack(tester);
      expect(spokenLabels(tester), containsAllInOrder(['add', ...tabs]));
      expect(await stage.press('add'), ['add']);

      stage.selectBar.value = null;
      await tester.pumpAndSettle();
      expect(spokenLabels(tester), containsAllInOrder([...player, ...tabs]));
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('behind a centred sheet the player is found and can be used, '
      'until a sheet from the bottom opens above it', (tester) async {
    for (final (window, player, tabs) in [
      (_phone, _phonePlayer, _tabs),
      (_desktop, _desktopPlayer, <String>[]),
    ]) {
      final stage = await _showFrame(tester, window);
      Future<void> expectUsable() async {
        expect(_spokenNames(tester), {'done', ...player, ...tabs});
        expect(await stage.press('pause'), ['pause']);
        expect(await stage.takesFocus('pause'), isTrue);
      }

      await stage.showPanelAt(.centred);
      await expectUsable();

      await stage.showPanelAt(.bottom);
      expect(_spokenNames(tester), {'done', ...tabs}, reason: '$window');

      await _goBack(tester);
      await expectUsable();
      await tester.pumpWidget(const SizedBox());
    }
  });
}

Set<String> _spokenNames(WidgetTester tester) => {
  for (final label in spokenLabels(tester))
    if (label.isNotEmpty) label,
};

void _focusTests() {
  testWidgets('no part of the player or of the bar of a page takes the '
      'keyboard focus while a sheet from the bottom is open, and the player '
      'has it again when the sheet has closed', (tester) async {
    for (final window in [_phone, _desktop]) {
      final stage = await _showFrame(tester, window);
      expect(await stage.takesFocus('pause'), isTrue);
      final pause = stage.placeOf('pause');

      await stage.showPanelAt(.bottom);
      for (final name in _phonePlayer) {
        expect(await stage.takesFocus(name), isFalse, reason: '$window $name');
      }
      await _goBack(tester);
      expect(stage.focusedPlace, pause, reason: '$window');

      await stage.showPanelAt(.bottom);
      stage.selectBar.value = 60;
      await tester.pumpAndSettle();
      expect(await stage.takesFocus('add'), isFalse, reason: '$window');
      await _goBack(tester);
      expect(await stage.takesFocus('add'), isTrue, reason: '$window');
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('backwards from the first tab the keyboard goes past the player '
      'into the sheet from the bottom', (tester) async {
    final stage = await _showFrame(tester, _phone);
    await stage.showPanelAt(.bottom);
    tester.semantics.performAction(
      find.semantics.byLabel('Home'),
      SemanticsAction.focus,
    );
    await tester.pump();
    expect(stage.focusedPlace, const Rect.fromLTRB(0, 788, 97.5, 832));

    await tester.sendKeyDownEvent(LogicalKeyboardKey.shift);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shift);
    await tester.pump();

    expect(stage.focusedPlace, stage.placeOf('done'));
  });
}

void _buildTests() {
  testWidgets('a panel that enters and leaves while a page is built hides the '
      'player and shows it again', (tester) async {
    final stage = await _showFrame(tester, _phone);
    final area = stage.area;
    Future<void> whileBuilding(VoidCallback act) async {
      stage.isPageOpen.value = false;
      await tester.pumpAndSettle();
      stage
        ..whileBuildingPage = act
        ..isPageOpen.value = true;
      await tester.pumpAndSettle();
      stage.whileBuildingPage = null;
    }

    late OpenPanel panel;
    await whileBuilding(() => panel = stage.enter(area, coversPlayer: true));
    expect(_spokenNames(tester), _tabs.toSet());

    await whileBuilding(panel.leave);
    expect(_spokenNames(tester), containsAll(_phonePlayer));
  });

  testWidgets('the player stays hidden when one panel goes and the next comes '
      'at once', (tester) async {
    final stage = await _showFrame(tester, _phone);
    final first = stage.enter(stage.area, coversPlayer: true);
    await tester.pumpAndSettle();

    first.leave();
    stage.enter(stage.area, coversPlayer: true);
    await tester.pumpAndSettle();

    expect(_spokenNames(tester), _tabs.toSet());
    expect(await stage.takesFocus('pause'), isFalse);
  });
}
