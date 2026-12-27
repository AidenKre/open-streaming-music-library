import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/menu.dart';
import 'package:frontend/ui/design/panel_route.dart';
import 'package:frontend/ui/design/pressable.dart';
import 'package:frontend/ui/design/sheet.dart';
import 'package:frontend/ui/design/sign.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/pressables.dart';
import '../../helpers/typed_parts.dart';
import 'menu_stage.dart';
import 'panel_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _arrowTests();
  _enterTests();
  _pressTests();
  _choiceTests();
  _followUpTests();
  _screenReaderTests();
  _sheetTests();
  _rowTests();
  _narrowTests();
}

const _down = LogicalKeyboardKey.arrowDown;
const _up = LogicalKeyboardKey.arrowUp;
const _left = LogicalKeyboardKey.arrowLeft;
const _right = LogicalKeyboardKey.arrowRight;

/// Items of every kind that can be pressed, one of them off.
List<MenuItem> _itemsOf(MenuStage stage) => [
  const MenuHeader(title: 'Soft Moon', subtitle: 'Mira Velde'),
  stage.action('Play'),
  stage.action('Convert', disabledBecause: 'Not without a connection.'),
  MenuSplit(stage.action('+ Queue'), stage.action('Play next')),
  const MenuSeparator(),
  stage.choice('Title'),
];

const _labels = ['Play', 'Convert', '+ Queue', 'Play next', 'Title'];

/// Expects that each key takes the focus to the item beside it.
Future<void> _expectSteps(
  WidgetTester tester,
  MenuStage stage,
  List<(LogicalKeyboardKey, String)> steps,
) async {
  for (final (index, (key, label)) in steps.indexed) {
    await pressKey(tester, key);
    expect(
      stage.focusedOf(_labels),
      label,
      reason: 'step ${index + 1}, ${key.keyLabel}',
    );
  }
}

void _arrowTests() {
  testWidgets('the arrows go from row to row past what cannot be pressed, '
      'round at the ends, and between the halves of a split row', (
    tester,
  ) async {
    final stage = MenuStage(tester);
    await stage.show();
    await stage.openMenu(_itemsOf(stage));
    expect(stage.focusedOf(_labels), isNull);

    await _expectSteps(tester, stage, const [
      (_down, 'Play'),
      (_down, '+ Queue'),
      (_right, 'Play next'),
      (_right, 'Play next'),
      (_down, 'Title'),
      (_down, 'Play'),
      (_up, 'Title'),
      (_up, '+ Queue'),
      (_left, '+ Queue'),
      (_right, 'Play next'),
      (_left, '+ Queue'),
      (_right, 'Play next'),
      (_up, 'Play'),
    ]);
    await goBack(tester);

    await stage.openMenu(_itemsOf(stage));
    await _expectSteps(tester, stage, const [(_up, 'Title')]);
  });

  testWidgets('the arrows come to the half of a split row that is on, and '
      'pass over a row with none', (tester) async {
    final stage = MenuStage(tester);
    await stage.show();
    await stage.openMenu([
      stage.action('Play'),
      MenuSplit(
        stage.action('+ Queue', enabled: false),
        stage.action('Play next'),
      ),
      MenuSplit(
        stage.action('Convert', enabled: false),
        stage.action('Title', enabled: false),
      ),
    ]);

    await _expectSteps(tester, stage, const [
      (_down, 'Play'),
      (_down, 'Play next'),
      (_left, 'Play next'),
      (_down, 'Play'),
    ]);
  });

  testWidgets('the row that gets the focus is scrolled into view', (
    tester,
  ) async {
    final stage = MenuStage(tester);
    await stage.show(window: const Size(300, 320));
    await stage.openMenu([for (var i = 0; i < 12; i++) stage.action('Row $i')]);

    await pressKey(tester, _up);
    await tester.pumpAndSettle();
    expect(stage.placeOf('Row 11').dy, inInclusiveRange(8, 312));

    await pressKey(tester, _down);
    await tester.pumpAndSettle();
    expect(stage.placeOf('Row 0').dy, inInclusiveRange(8, 312));
  });
}

void _enterTests() {
  testWidgets('Enter calls the item with the focus and closes the menu, and '
      'does nothing before an arrow', (tester) async {
    final stage = MenuStage(tester);
    await stage.show();

    for (final (keys, label) in const [
      ([_down], 'Play'),
      ([_down, _down], '+ Queue'),
      ([_down, _down, _right], 'Play next'),
      ([_up], 'Title'),
    ]) {
      await stage.openMenu(_itemsOf(stage));
      await pressKey(tester, LogicalKeyboardKey.enter);
      expect(stage.isOpen, isTrue);
      expect(stage.called, isEmpty);

      for (final key in keys) {
        await pressKey(tester, key);
      }
      await pressKey(tester, LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      expect(stage.called, [label]);
      expect(stage.isOpen, isFalse);
      expect(stage.focused, 'opener');
      stage.called.clear();
    }
    expect(stage.parts.reports, isEmpty);
  });
}

void _pressTests() {
  testWidgets('a press calls the half of a split row that it is on, once, '
      'however fast the presses follow', (tester) async {
    final stage = MenuStage(tester);
    await stage.show();

    for (final (first, second) in const [
      ('+ Queue', 'Play next'),
      ('Play next', '+ Queue'),
      ('Play', 'Play'),
    ]) {
      await stage.openMenu(_itemsOf(stage));
      final again = stage.placeOf(second);
      await tester.tapAt(stage.placeOf(first));
      await tester.tapAt(again);
      await tester.pump(const Duration(milliseconds: 20));
      await tester.tapAt(again);
      await tester.pumpAndSettle();

      expect(stage.called, [first]);
      expect(stage.answers, ['closed']);
      stage.called.clear();
      stage.answers.clear();
    }
    expect(stage.parts.reports, isEmpty);
  });

  testWidgets('the halves of a split row stand side by side and take a press '
      'up to where they meet', (tester) async {
    final stage = MenuStage(tester);
    await stage.show();

    for (final (label, aside) in const [
      ('+ Queue', -12.0),
      ('Play next', 12.0),
    ]) {
      await stage.openMenu(_itemsOf(stage));
      final middle = stage.paper.center.dx;
      final place = stage.placeOf(label);
      expect((place.dx - middle).sign, aside.sign);

      await stage.pressAt(Offset(middle + aside, place.dy));
      expect(stage.called, [label]);
      stage.called.clear();
    }
  });

  testWidgets('an item that is off takes a press and does nothing, with a '
      'reason or without', (tester) async {
    final stage = MenuStage(tester);
    await stage.show();
    await stage.openMenu([
      stage.action('Convert', disabledBecause: 'Not without a connection.'),
      stage.action('Download', enabled: false),
      stage.action('Play'),
    ]);

    await stage.press('Convert');
    await stage.press('Not without a connection.');
    await stage.press('Download');

    expect(stage.isOpen, isTrue);
    expect(stage.called, isEmpty);
    expect(stage.parts.reports, isEmpty);
    await stage.press('Play');
    expect(stage.called, ['Play']);
  });
}

void _choiceTests() {
  testWidgets('only the chosen one of several is ticked; a press on it closes '
      'the menu and calls nothing, one on another calls that', (tester) async {
    final stage = MenuStage(tester);
    await stage.show();
    final items = [
      const MenuCaption('Sort by'),
      stage.choice('Title'),
      stage.choice('Artist', isChosen: true),
      stage.choice('Year'),
    ];

    await stage.openMenu(items, width: .narrow);
    final artist = tester.getRect(find.text('Artist'));
    final ticks = find.textContaining(OsmlSign.boxTick);
    expect(ticks, findsWidgets);
    for (final tick in ticks.evaluate()) {
      final place = tester.getCenter(
        find.byElementPredicate((it) => it == tick),
      );
      expect(place.dy, closeTo(artist.center.dy, 3));
      expect(place.dx, lessThan(artist.left));
    }
    for (final (label, isChosen) in const [
      ('Title', false),
      ('Artist', true),
      ('Year', false),
    ]) {
      expect(
        spokenNode(label),
        isSemantics(
          isButton: true,
          hasCheckedState: true,
          isChecked: isChosen,
          hasTapAction: true,
        ),
        reason: label,
      );
    }

    await stage.press('Artist');
    expect(stage.isOpen, isFalse);
    expect(stage.called, isEmpty);

    await stage.openMenu(items, width: .narrow);
    await stage.press('Year');
    expect(stage.isOpen, isFalse);
    expect(stage.called, ['Year']);
  });
}

void _followUpTests() {
  testWidgets('what an item opens stays open when the menu has closed, a panel '
      'or another menu', (tester) async {
    final stage = MenuStage(tester);
    await stage.show();

    await stage.openMenu([
      stage.action(
        'Delete download',
        then: () => unawaited(
          showPanel<void>(
            stage.contextOf('opener'),
            builder: stage.panelOf(['question']),
          ),
        ),
      ),
    ]);
    await stage.press('Delete download');
    expect(stage.isOpen, isFalse);
    expect(stage.shows('question'), isTrue);
    expect(stage.answers, ['closed']);
    await goBack(tester);
    expect(stage.shows('question'), isFalse);

    await stage.openMenu([
      stage.action(
        'Sort',
        then: () => unawaited(
          showMenu(
            stage.contextOf('opener'),
            anchor: menuButton,
            builder: (_) =>
                Menu(name: 'Sort by', items: [stage.action('Year')]),
          ),
        ),
      ),
    ]);
    await stage.press('Sort');
    expect(find.text('Sort'), findsNothing);
    await stage.press('Year');
    expect(stage.called, ['Delete download', 'Sort', 'Year']);
    expect(stage.isOpen, isFalse);
  });
}

void _screenReaderTests() {
  testWidgets('a screen reader hears the name of the menu, finds its head and '
      'each half of a split row, reads why an item is off, and finds nothing '
      'of the page', (tester) async {
    final stage = MenuStage(tester);
    await stage.show();
    await stage.openMenu(_itemsOf(stage));

    expect(
      find.semantics
          .byPredicate(
            (node) => node.getSemanticsData().flagsCollection.namesRoute,
          )
          .evaluate()
          .map((node) => node.label),
      contains('Night Drive'),
    );
    final spoken = spokenLabels(tester).join('\n');
    expect(spoken, stringContainsInOrder(['Soft Moon', 'Mira Velde', 'Play']));
    expect(stage.spoken.intersection(const {'page', 'opener'}), isEmpty);

    final off = find.semantics
        .byLabel(RegExp(r'^Convert\s+Not without a connection\.$'))
        .evaluate()
        .single;
    expect(
      off,
      isSemantics(
        isButton: true,
        hasEnabledState: true,
        isEnabled: false,
        hasTapAction: false,
      ),
    );

    for (final half in const ['+ Queue', 'Play next']) {
      expect(
        spokenNode(half),
        isSemantics(isButton: true, isEnabled: true, hasTapAction: true),
        reason: half,
      );
    }
    tester.semantics.tap(find.semantics.byLabel('Play next'));
    await tester.pumpAndSettle();
    expect(stage.called, ['Play next']);
    expect(stage.isOpen, isFalse);
  });
}

void _sheetTests() {
  testWidgets('in a sheet the same items take keys and presses, close the '
      'sheet and are called once', (tester) async {
    final stage = MenuStage(tester);
    await stage.show();
    Future<void> openSheet() => stage.open(
      (_) => Sheet(name: 'Soft Moon', child: MenuItems(_itemsOf(stage))),
      place: .bottom,
    );

    await openSheet();
    final next = stage.placeOf('Play next');
    await tester.tapAt(next);
    await tester.tapAt(next);
    await tester.pumpAndSettle();
    expect(stage.called, ['Play next']);
    expect(find.byType(Sheet), findsNothing);
    expect(stage.answers, [null]);

    await openSheet();
    await _expectSteps(tester, stage, const [
      (_down, 'Play'),
      (_down, '+ Queue'),
      (_down, 'Title'),
    ]);
    await pressKey(tester, LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(stage.called, ['Play next', 'Title']);
    expect(find.byType(Sheet), findsNothing);
  });
}

void _rowTests() {
  testWidgets('a row is 44 pixels high and grows with a reason or a long '
      'label, while a long head keeps to its lines', (tester) async {
    final stage = MenuStage(tester);
    await stage.show();
    const long = 'Everything that was ever recorded by The Quiet Engines';
    await stage.openMenu([
      const MenuHeader(title: long, subtitle: long),
      stage.action('Play'),
      stage.action('Shuffle'),
      stage.action('Convert', disabledBecause: 'Not without a connection.'),
      stage.action('Get info'),
      stage.action('Remove $long'),
    ]);

    double topOf(String label) => tester.getRect(find.text(label)).top;
    expect(topOf('Shuffle') - topOf('Play'), closeTo(44, 0.1));
    expect(
      topOf('Not without a connection.'),
      greaterThanOrEqualTo(tester.getRect(find.text('Convert')).bottom - 0.1),
    );
    expect(topOf('Get info') - topOf('Convert'), greaterThan(50));

    final head = find.text(long);
    expect(tester.getSize(head.first).height, lessThan(24));
    expect(tester.getSize(head.last).height, lessThan(24));
    expect(tester.getRect(head.first).right, lessThan(stage.paper.right));
    expect(tester.getSize(find.text('Remove $long')).height, greaterThan(30));
    expect(tester.takeException(), isNull);
  });

  testWidgets('the words of a menu grow with the text of the system up to '
      '130%', (tester) async {
    Future<double> heightAt(double scale) async {
      setTextScale(tester, scale);
      final stage = MenuStage(tester);
      await stage.show();
      await stage.openMenu([stage.action('Play')]);
      final height = tester.getSize(find.text('Play')).height;
      await goBack(tester);
      return height;
    }

    final regular = await heightAt(1);
    final largest = await heightAt(1.3);
    expect(largest, greaterThan(regular + 3));
    expect(await heightAt(2), closeTo(largest, 0.1));
  });
}

void _narrowTests() {
  testWidgets('a narrow menu grows with the text, so that its choices stay on '
      'one line, up to the room in the window', (tester) async {
    for (final (scale, window, width) in const [
      (0.8, compactWindow, 240.0),
      (1.0, compactWindow, 240.0),
      (1.3, compactWindow, 312.0),
      (2.0, compactWindow, 312.0),
      (1.3, Size(300, 600), 284.0),
    ]) {
      final reason = 'text at $scale in $window';
      setTextScale(tester, scale);
      final stage = MenuStage(tester);
      await stage.show(window: window);
      await stage.openMenu([
        stage.choice('Year'),
        stage.choice('Recently played'),
      ], width: .narrow);

      double heightOf(String label) => tester.getSize(find.text(label)).height;
      expect(stage.paper.width, closeTo(width, 0.1), reason: reason);
      expect(
        heightOf('Recently played'),
        closeTo(heightOf('Year'), 0.1),
        reason: reason,
      );
      await goBack(tester);
    }
  });

  testWidgets('the paper ends closer below a choice than below a framed row', (
    tester,
  ) async {
    final stage = MenuStage(tester);
    await stage.show();

    for (final (last, room) in [
      (stage.choice('Year'), 6.0),
      (stage.action('Year'), 8.0),
      (MenuSplit(stage.action('+ Queue'), stage.action('Year')), 8.0),
    ]) {
      await stage.openMenu([stage.action('Play'), last]);
      final row = find.ancestor(
        of: find.text('Year'),
        matching: find.byType(Pressable),
      );
      expect(
        stage.paper.bottom - tester.getRect(row).bottom,
        closeTo(room, 0.1),
        reason: '${last.runtimeType}',
      );
      await goBack(tester);
    }
  });
}
