import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/menu.dart';
import 'package:frontend/ui/design/panel_route.dart';
import 'package:frontend/ui/design/pressable.dart';
import 'package:frontend/ui/shell/tab_navigators.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/pressables.dart';
import 'app_frame_stage.dart';

typedef _Open = Future<void> Function(BuildContext row);

Future<void> _openSheet(BuildContext row, PanelPlace place) => showPanel<void>(
  row,
  place: place,
  builder: (_) => const SizedBox.square(dimension: 100),
);

Future<void> _openMenu(BuildContext row, {required VoidCallback onRename}) =>
    showMenu(
      row,
      anchor: menuAnchorOf(row),
      builder: (_) => Menu(
        name: 'Row',
        items: [MenuAction(sign: .play, label: 'Rename', onTap: onRename)],
      ),
    );

final _panels = <String, _Open>{
  'a menu': (row) => _openMenu(row, onRename: () {}),
  for (final place in PanelPlace.values)
    'a ${place.name} sheet': (row) => _openSheet(row, place),
};

/// The focus after a panel over a page in a tab, which has a focus scope of its
/// own beside the player.
void main() {
  setUpAll(loadAppFonts);

  _returnTests();
  _questionTests();
}

/// Shows two rows, of which 'row' opens what [open] opens. The player had the
/// focus, and then the row got it.
Future<FrameStage> _showOnRow(WidgetTester tester, _Open open) async {
  setWindow(tester, const Size(390, 844));
  final stage = FrameStage(
    tester,
    page: TabNavigators(
      rootOf: (_) => Column(
        children: [
          for (final name in ['row above', 'row'])
            Builder(
              builder: (context) => Pressable(
                key: ValueKey(name),
                onTap: () => unawaited(open(context)),
                builder: (_, _) => const SizedBox(width: 200, height: 48),
              ),
            ),
        ],
      ),
    ),
  );
  await stage.show();
  for (final name in ['row above', 'pause', 'row']) {
    expect(await stage.takesFocus(name), isTrue);
  }
  return stage;
}

Future<void> _press(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await tester.pumpAndSettle();
}

void _returnTests() {
  for (final MapEntry(key: name, value: open) in _panels.entries) {
    testWidgets('$name opened from a row by key gives the focus back to that '
        'row when the player had it before, and to the player when that had it '
        'last', (tester) async {
      final stage = await _showOnRow(tester, open);
      final row = stage.placeOf('row');

      for (var time = 0; time < 2; time++) {
        await _press(tester, LogicalKeyboardKey.enter);
        expect(stage.focusedPlace, isNot(row));
        await _press(tester, LogicalKeyboardKey.escape);
        expect(stage.focusedPlace, row);
      }

      expect(await stage.takesFocus('pause'), isTrue);
      await tester.tap(named('row'));
      await tester.pumpAndSettle();
      await _press(tester, LogicalKeyboardKey.escape);
      expect(stage.focusedPlace, stage.placeOf('pause'));
    });
  }
}

void _questionTests() {
  testWidgets('a question that an item of the menu of a row opens gives the '
      'focus back to that row', (tester) async {
    for (final place in PanelPlace.values) {
      final stage = await _showOnRow(
        tester,
        (row) =>
            _openMenu(row, onRename: () => unawaited(_openSheet(row, place))),
      );
      final row = stage.placeOf('row');

      await _press(tester, LogicalKeyboardKey.enter);
      await _press(tester, LogicalKeyboardKey.tab);
      await _press(tester, LogicalKeyboardKey.enter);
      expect(find.text('Rename'), findsNothing);
      expect(stage.focusedPlace, isNot(row));

      await _press(tester, LogicalKeyboardKey.escape);
      expect(stage.focusedPlace, row, reason: place.name);
      await tester.pumpWidget(const SizedBox());
    }
  });
}
