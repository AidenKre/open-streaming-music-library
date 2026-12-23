import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/dialog.dart';
import 'package:frontend/ui/design/display.dart';
import 'package:frontend/ui/design/torn_sheet.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/pressables.dart';
import 'panel_stage.dart';
import 'print_piece.dart';

void main() {
  setUpAll(loadAppFonts);

  _placeTests();
  _heightTests();
  _buttonTests();
  _loneButtonTests();
  _focusTests();
  _cancelTests();
  _nameTests();
  _destructiveTests();
}

Rect _paper(WidgetTester tester) => tester.getRect(find.byType(TornSheet));

Finder _drawingOf(String name) => find.byKey(ValueKey('drawing of $name'));

const _content = ValueKey('content');

/// A dialog with the parts 'Cancel' and 'Main' as its buttons, [height] pixels
/// of content between a part 'top' and a part 'end', and that content as wide
/// as it may be.
Widget _dialog(
  PanelStage stage, {
  double height = 206,
  bool isDestructive = false,
}) => Dialog(
  name: 'Delete 3 tracks?',
  isDestructive: isDestructive,
  buttons: [
    stage.part('Cancel', size: const Size(90, 44)),
    stage.part('Main', size: const Size(120, 44)),
  ],
  child: SizedBox(
    key: _content,
    width: double.infinity,
    height: height,
    child: Column(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [stage.part('top'), stage.part('end')],
    ),
  ),
);

void _placeTests() {
  testWidgets('a dialog leaves 16 pixels at each side of a phone, and is 440 '
      'wide on a wider window', (tester) async {
    for (final (window, width) in const [
      (390.0, 358.0),
      (599.0, 567.0),
      (600.0, 440.0),
      (1280.0, 440.0),
    ]) {
      final stage = PanelStage(tester);
      await stage.show(window: Size(window, 800), heights: wideBar);
      await stage.open((_) => _dialog(stage));

      final paper = _paper(tester);
      expect(paper.width, width, reason: '$window');
      expect(paper.center.dx, window / 2, reason: '$window');
      await goBack(tester);
    }
  });

  // As the question before a deletion is drawn: 382 pixels high, its content
  // 88 below the top edge, its buttons 48 high and 22 above the bottom edge.
  for (final (size, window, bar, places) in const [
    (
      'a phone',
      compactWindow,
      compactBar,
      (
        paper: Rect.fromLTWH(16, 175, 358, 382),
        content: Rect.fromLTWH(34, 263, 322, 206),
        cancel: Rect.fromLTWH(34, 487, 155, 48),
        main: Rect.fromLTWH(201, 487, 155, 48),
        gap: 12.0,
      ),
    ),
    (
      'a wide window',
      wideWindow,
      wideBar,
      (
        paper: Rect.fromLTWH(420, 178, 440, 382),
        content: Rect.fromLTWH(456, 266, 368, 206),
        cancel: Rect.fromLTWH(456, 490, 177, 48),
        main: Rect.fromLTWH(647, 490, 177, 48),
        gap: 14.0,
      ),
    ),
  ]) {
    testWidgets('on $size a dialog stands in the middle above the bar, with '
        'its name in the middle and two equal buttons', (tester) async {
      final stage = PanelStage(tester);
      await stage.show(window: window, heights: bar);
      await stage.open((_) => _dialog(stage));

      Matcher at(Rect place) => rectMoreOrLessEquals(place, epsilon: 1);
      expect(_paper(tester), at(places.paper));
      expect(tester.getRect(find.byKey(_content)), at(places.content));
      expect(targetOf(tester, 'Cancel'), at(places.cancel));
      expect(targetOf(tester, 'Main'), at(places.main));
      expect(
        targetOf(tester, 'Main').left - targetOf(tester, 'Cancel').right,
        closeTo(places.gap, 0.1),
      );
      // The parts ask for 44.
      for (final name in ['Cancel', 'Main']) {
        expect(tester.getSize(_drawingOf(name)).height, 48, reason: name);
      }

      final name = find.byType(Display);
      expect(tester.widget<Display>(name).textAlign, TextAlign.center);
      expect(
        tester.getRect(name).center.dx,
        closeTo(places.paper.center.dx, 0.1),
      );
    });
  }
}

void _heightTests() {
  testWidgets('a long dialog above the mini player and the tabs scrolls '
      'inside and leaves both clear, and its buttons stay', (tester) async {
    final stage = PanelStage(tester);
    await stage.show();
    await stage.open((_) => _dialog(stage, height: 3000));

    // 24 pixels inside the 732 above the bar.
    expect(
      _paper(tester),
      rectMoreOrLessEquals(const Rect.fromLTRB(16, 24, 374, 708), epsilon: 0.1),
    );
    final main = targetOf(tester, 'Main');
    expect(main.bottom, closeTo(686, 1));
    expect(named('end').hitTestable(), findsNothing);
    expect(
      tester.getRect(find.byType(SingleChildScrollView)).bottom,
      lessThan(main.top - 17.9),
    );

    await tester.drag(named('top'), const Offset(0, -4000));
    await tester.pumpAndSettle();
    expect(named('end').hitTestable(), findsOneWidget);
    expect(targetOf(tester, 'end').bottom, lessThan(main.top - 17.9));
    expect(targetOf(tester, 'Main'), main);

    await stage.pressAt(targetOf(tester, 'player').center);
    await stage.pressAt(targetOf(tester, 'tabs').center);
    expect(stage.parts.reports, ['player: tap', 'tabs: tap']);
    expect(find.byType(Dialog), findsOneWidget);
  });

  testWidgets('a dialog as high as the highest approved one shows all of its '
      'content', (tester) async {
    final stage = PanelStage(tester);
    await stage.show();
    await stage.open((_) => _dialog(stage, height: 476));
    expect(_paper(tester).height, closeTo(652, 1));

    final end = targetOf(tester, 'end');
    expect(end.bottom, lessThan(targetOf(tester, 'Main').top + 0.1));
    await tester.drag(named('top'), const Offset(0, -300));
    await tester.pumpAndSettle();
    expect(targetOf(tester, 'end'), end);
  });
}

void _buttonTests() {
  testWidgets('where a button needs more than half of the line, each has a '
      'line of its own, the last one on top', (tester) async {
    for (final (window, bar, needed, line) in const [
      (compactWindow, compactBar, 160.0, 322.0),
      (wideWindow, wideBar, 180.0, 368.0),
    ]) {
      final stage = PanelStage(tester);
      await stage.show(window: window, heights: bar);
      await stage.open(
        (_) => Dialog(
          name: 'Reset',
          buttons: [
            stage.part('Cancel'),
            stage.part('Main', size: Size(needed, 48)),
          ],
          child: const SizedBox(height: 40),
        ),
      );

      final cancel = targetOf(tester, 'Cancel');
      final main = targetOf(tester, 'Main');
      expect(main.bottom, lessThan(cancel.top), reason: '$window');
      expect(main.width, closeTo(line, 0.1), reason: '$window');
      expect(cancel.width, closeTo(line, 0.1), reason: '$window');
      expect(cancel.bottom, lessThan(_paper(tester).bottom - 20));
      await goBack(tester);
    }
  });
}

void _loneButtonTests() {
  testWidgets('a button alone is 180 pixels wide, or as wide as it needs up to '
      'the whole line, in the middle of the dialog', (tester) async {
    for (final (window, bar, line) in const [
      (compactWindow, compactBar, 322.0),
      (wideWindow, wideBar, 368.0),
    ]) {
      for (final (needed, width) in [
        (90.0, 180.0),
        (250.0, 250.0),
        (900.0, line),
      ]) {
        final stage = PanelStage(tester);
        await stage.show(window: window, heights: bar);
        await stage.open(
          (_) => Dialog(
            name: 'Reset',
            buttons: [stage.part('Cancel', size: Size(needed, 44))],
            child: const SizedBox(height: 40),
          ),
        );

        final reason = '$needed in $window';
        final cancel = tester.getRect(_drawingOf('Cancel'));
        final paper = _paper(tester);
        expect(cancel.width, closeTo(width, 0.1), reason: reason);
        expect(cancel.height, 48, reason: reason);
        expect(cancel.center.dx, closeTo(paper.center.dx, 0.1), reason: reason);
        expect(cancel.bottom, closeTo(paper.bottom - 22, 0.1), reason: reason);
        await goBack(tester);
      }
    }
  });
}

void _focusTests() {
  testWidgets('the keyboard focus goes round in an open dialog, and is back on '
      'what opened it afterwards', (tester) async {
    final stage = PanelStage(tester);
    await stage.show();
    await stage.open((_) => _dialog(stage));

    final reached = <String?>[];
    for (var press = 0; press < 8; press++) {
      await pressKey(tester, LogicalKeyboardKey.tab);
      reached.add(stage.focused);
    }
    expect(reached.toSet(), {'top', 'end', 'Cancel', 'Main'});

    await goBack(tester);
    expect(find.byType(Dialog), findsNothing);
    expect(stage.focused, 'opener');
  });
}

void _cancelTests() {
  testWidgets('back and Escape close a dialog without an answer, a press on '
      'its bare paper does not', (tester) async {
    final stage = PanelStage(tester);
    await stage.show();

    for (final way in ['back', 'Escape']) {
      await stage.open((_) => _dialog(stage));
      await stage.pressAt(_paper(tester).bottomLeft + const Offset(9, -60));
      expect(find.byType(Dialog), findsOneWidget, reason: way);

      await cancels[way]!(tester);
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsNothing, reason: way);
      expect(stage.answers, [null], reason: way);
      stage.answers.clear();
    }
    expect(stage.parts.reports, isEmpty);
  });
}

void _nameTests() {
  testWidgets('a screen reader says the name of a dialog when it opens, and '
      'reads it again as its heading', (tester) async {
    final stage = PanelStage(tester);
    await stage.show();
    await stage.open((_) => _dialog(stage));

    expect(spokenOnOpening(), 'Delete 3 tracks?');
    final headings = find.semantics.byPredicate(
      (node) => node.getSemanticsData().flagsCollection.isHeader,
    );
    expect(
      [for (final heading in headings.evaluate()) heading.label],
      ['Delete 3 tracks?'],
    );
  });
}

void _destructiveTests() {
  testWidgets('only a destructive dialog has a dotted line above its buttons, '
      'which stays while a long content scrolls', (tester) async {
    final stage = PanelStage(tester);
    await stage.show(window: wideWindow, heights: wideBar, tokens: plainInks);

    for (final isDestructive in [false, true]) {
      await stage.open(
        (_) => _dialog(stage, height: 3000, isDestructive: isDestructive),
      );
      await tester.drag(named('top'), const Offset(0, -500));
      await tester.pumpAndSettle();

      final buttons = targetOf(
        tester,
        'Cancel',
      ).expandToInclude(targetOf(tester, 'Main'));
      final dots = (await stage.picture()).boundsOf(
        Rect.fromLTRB(
          buttons.left - 4,
          buttons.top - 22,
          buttons.right + 4,
          buttons.top - 5,
        ),
        (it) => it.r > 0.5 && it.g > 0.5 && it.b < 0.28,
      );
      expect(dots != null, isDestructive);
      if (dots != null) {
        expect(dots.left, closeTo(buttons.left, 6));
        expect(dots.right, closeTo(buttons.right, 6));
        expect(dots.center.dy, closeTo(buttons.top - 12, 3));
        expect(dots.height, lessThan(6));
      }
      await goBack(tester);
    }
  });
}
