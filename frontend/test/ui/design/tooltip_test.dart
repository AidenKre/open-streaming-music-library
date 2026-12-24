import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/round_button.dart';
import 'package:frontend/ui/design/tokens.dart';
import 'package:frontend/ui/design/tooltip.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/mouse.dart';
import '../../helpers/pressables.dart';
import '../../helpers/typed_parts.dart';

const _awayFromIt = Offset(10, 10);

final _message = find.text('Next track', findRichText: true);
final _tip = find.byType(Tooltip);

/// A button with a tooltip, whose presses are added to [presses].
Widget _button({String message = 'Next track', List<String>? presses}) =>
    Tooltip(
      message: message,
      child: RoundButton(
        sign: .next,
        label: 'Next track',
        onTap: () => presses?.add('next'),
      ),
    );

void main() {
  setUpAll(loadAppFonts);

  _shownTests();
  _paintedTests();
  _touchTests();
  _placeTests();
  _movedTests();
  _spokenTests();
}

void _shownTests() {
  testWidgets('a tooltip shows while a mouse is over its child', (
    tester,
  ) async {
    await showPressables(tester, [_button()]);
    final mouse = await mouseAt(tester, _awayFromIt);
    addTearDown(mouse.removePointer);
    await tester.pump();
    expect(_message, findsNothing);

    await mouse.moveTo(tester.getCenter(_tip));
    await tester.pumpAndSettle();
    expect(_message, findsOneWidget);

    await mouse.moveTo(_awayFromIt);
    await tester.pumpAndSettle();
    expect(_message, findsNothing);
  });

  testWidgets('a tooltip shows while the keyboard is on its child', (
    tester,
  ) async {
    await showPressables(tester, [
      _button(),
      RoundButton(sign: .repeat, label: 'Repeat', onTap: () {}),
    ]);

    await pressKey(tester, LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    expect(_message, findsOneWidget);

    await pressKey(tester, LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    expect(_message, findsNothing);
  });

  testWidgets('a tooltip stays until both the mouse and the keyboard have '
      'left its child', (tester) async {
    await showPressables(tester, [_button()]);
    final mouse = await mouseAt(tester, _awayFromIt);
    addTearDown(mouse.removePointer);

    for (final leavesFirst in ['mouse', 'keyboard']) {
      await mouse.moveTo(tester.getCenter(_tip));
      await pressKey(tester, LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(_message, findsOneWidget);

      Future<void> moveOff() => mouse.moveTo(_awayFromIt);
      void blur() => FocusManager.instance.primaryFocus!.unfocus();
      leavesFirst == 'mouse' ? await moveOff() : blur();
      await tester.pumpAndSettle();
      expect(_message, findsOneWidget, reason: '$leavesFirst left first');

      leavesFirst == 'mouse' ? blur() : await moveOff();
      await tester.pumpAndSettle();
      expect(_message, findsNothing, reason: '$leavesFirst left first');
    }
  });
}

void _paintedTests() {
  testWidgets('the message of a tooltip stands on a slip of paper', (
    tester,
  ) async {
    await showPressables(tester, [
      // The slip is painted in the overlay, so that has to be in the picture.
      SizedBox(
        width: 300,
        height: 200,
        child: Overlay.wrap(child: Center(child: _button())),
      ),
    ]);
    final paper = OsmlTokens.dark.color(.panelAlt);
    expect(await boundsOf(tester, paper), isNull);

    await pressKey(tester, LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();

    final slip = await boundsOf(tester, paper);
    expect(slip, isNotNull);
    expect(slip!.expandToInclude(tester.getRect(_message)), slip);
  });
}

void _touchTests() {
  testWidgets('a touch presses the child and shows no tooltip, and hides the '
      'one of the keyboard', (tester) async {
    final presses = <String>[];
    await showPressables(tester, [_button(presses: presses)]);

    await tester.tap(_tip);
    await tester.pumpAndSettle();
    expect(_message, findsNothing, reason: 'a tap');
    expect(presses, ['next']);

    final finger = await tester.startGesture(tester.getCenter(_tip));
    await tester.pump(kLongPressTimeout * 2);
    expect(_message, findsNothing, reason: 'a long press');
    await finger.up();
    await tester.pumpAndSettle();
    expect(_message, findsNothing, reason: 'after a long press');

    await pressKey(tester, LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    expect(_message, findsOneWidget, reason: 'the keyboard');
    await tester.tapAt(_awayFromIt);
    await tester.pumpAndSettle();
    expect(_message, findsNothing, reason: 'the focus is hidden');
  });

  testWidgets('a press on a tooltip reaches the part under it', (tester) async {
    final parts = Pressables();
    await showPressables(tester, [
      Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _button(presses: parts.reports),
          parts('under', drawing: const Size(200, 100)),
        ],
      ),
    ]);
    await pressKey(tester, LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();

    final slip = tester.getCenter(_message);
    expect(targetOf(tester, 'under').contains(slip), isTrue);
    await tester.tapAt(slip);

    expect(parts.reports, ['under: tap']);
  });
}

void _placeTests() {
  testWidgets('a tooltip stands beside its child and wholly on the screen, '
      'also at the edges and with a long message', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    setTextScale(tester, 1.3);
    const long =
        'Plays the next track of the queue, or the first one again when '
        'the queue has ended';
    final screen = Offset.zero & tester.view.physicalSize;
    final mouse = await mouseAt(tester, const Offset(195, 200));
    addTearDown(mouse.removePointer);

    for (final message in ['Next track', long]) {
      for (final corner in [
        Alignment.topLeft,
        Alignment.topRight,
        Alignment.bottomLeft,
        Alignment.bottomRight,
        Alignment.center,
      ]) {
        await showPressables(tester, [
          SizedBox.fromSize(
            size: screen.size,
            child: Align(
              alignment: corner,
              child: _button(message: message),
            ),
          ),
        ]);
        final child = tester.getRect(_tip);
        await mouse.moveTo(child.center);
        await tester.pumpAndSettle();

        final reason = '$message at $corner';
        final slip = tester.getRect(find.text(message, findRichText: true));
        expect(tester.takeException(), isNull, reason: reason);
        expect(screen.expandToInclude(slip), screen, reason: reason);
        expect(slip.overlaps(child), isFalse, reason: reason);
        final gap = corner.y > 0
            ? child.top - slip.bottom
            : slip.top - child.bottom;
        expect(gap, inInclusiveRange(0, 24), reason: reason);
        expect(tester.getRect(_tip), child, reason: '$reason, the child');

        await mouse.moveTo(const Offset(195, 200));
        await tester.pumpAndSettle();
      }
    }
  });

  testWidgets('the message of a tooltip grows with the system up to 130%', (
    tester,
  ) async {
    final mouse = await mouseAt(tester, _awayFromIt);
    addTearDown(mouse.removePointer);
    final sizes = <double, Size>{};
    for (final scale in [1.0, 1.3, 2.0]) {
      setTextScale(tester, scale);
      await showPressables(tester, [_button()]);
      await mouse.moveTo(tester.getCenter(_tip));
      await tester.pumpAndSettle();
      sizes[scale] = tester.getSize(_message);
    }

    expect(sizes[1.3]!.width, closeTo(sizes[1.0]!.width * 1.3, 2));
    expect(sizes[2.0], sizes[1.3]);
  });
}

void _movedTests() {
  testWidgets('a tooltip that is shown goes along when its child moves', (
    tester,
  ) async {
    Future<void> showAt(Alignment alignment) => showPressables(tester, [
      SizedBox(
        width: 600,
        height: 400,
        child: Align(alignment: alignment, child: _button()),
      ),
    ]);
    await showAt(Alignment.topLeft);
    await pressKey(tester, LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    final before = tester.getRect(_tip);

    await showAt(Alignment.center);
    await tester.pump();

    final child = tester.getRect(_tip);
    expect(child, isNot(before));
    final slip = tester.getRect(_message);
    expect(slip.top - child.bottom, inInclusiveRange(0, 24));
    expect(slip.center.dx, closeTo(child.center.dx, 1));
  });
}

void _spokenTests() {
  testWidgets('a screen reader hears the label of the child once, without '
      'the tooltip', (tester) async {
    await showPressables(tester, [_button(message: 'Skip to the next track')]);
    await pressKey(tester, LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    expect(
      find.text('Skip to the next track', findRichText: true),
      findsOneWidget,
    );

    expect(spokenLabels(tester), ['Next track']);
    expect(spokenNode('Next track').tooltip, isEmpty);
  });
}
