import 'dart:ui' show CheckedState;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/tick_box.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/mouse.dart';
import '../../helpers/pressables.dart';
import '../../helpers/typed_parts.dart';
import 'collection_row_samples.dart';
import 'track_row_stage.dart';

const _buttons = ['PLAY NEXT', 'QUEUE', '...'];

/// Which of [_buttons] the row has typed.
List<String> _typedButtons(WidgetTester tester) {
  final typed = typedOnRow(tester);
  return [
    for (final word in _buttons)
      if (typed.contains(word)) word,
  ];
}

/// Brings a mouse over the name of the row. It leaves with the end of the test.
Future<TestGesture> _hover(WidgetTester tester, RowKind kind) async {
  final mouse = await mouseAt(tester, placeOf(tester, kind.sampleName).center);
  addTearDown(mouse.removePointer);
  await tester.pump();
  return mouse;
}

/// Asks the row for its menu in every way there is, with [_menuReports].
Future<void> _askForMenu(WidgetTester tester, RowKind kind) async {
  final name = placeOf(tester, kind.sampleName).center;
  await tester.longPressAt(name);
  await rightClickAt(tester, name);
  await tapWords(tester, '...');
  askSpokenRowForMoreActions(tester, kind.sampleName);
  await pressKey(tester, LogicalKeyboardKey.tab);
  await pressKey(tester, LogicalKeyboardKey.contextMenu);
  await pressShiftF10(tester);
  await dropFocus(tester);
}

const _menuReports = [
  'long press c9',
  'right-click c9',
  'more c9',
  'long press c9',
  'right-click c9',
  'right-click c9',
];

void main() {
  setUpAll(loadAppFonts);

  for (final kind in RowKind.values) {
    _shownTests(kind);
    _actionTests(kind);
    _openTests(kind);
    _menuTests(kind);
    _pickingTests(kind);
    _groundTests(kind);
  }
}

void _shownTests(RowKind kind) {
  for (final alwaysShowsMore in [true, false]) {
    final atRest = [if (alwaysShowsMore) '...'];

    testWidgets('a wide ${kind.name} row shows its actions and then the menu '
        'button under a mouse and while the keyboard is in it, always shows '
        'that button: $alwaysShowsMore', (tester) async {
      await showRow(
        tester,
        sampleRow(kind, RowReports(), alwaysShowsMore: alwaysShowsMore),
      );
      expect(_typedButtons(tester), atRest);

      final mouse = await _hover(tester, kind);
      expect(_typedButtons(tester), _buttons);
      final lefts = [for (final word in _buttons) placeOf(tester, word).left];
      expect(lefts, [...lefts]..sort());
      await mouse.moveTo(Offset.zero);
      await tester.pump();
      expect(_typedButtons(tester), atRest);

      await pressKey(tester, LogicalKeyboardKey.tab);
      expect(_typedButtons(tester), _buttons);
      await dropFocus(tester);
      expect(_typedButtons(tester), atRest);
    });
  }

  testWidgets('a compact ${kind.name} row never shows its actions', (
    tester,
  ) async {
    await showRow(tester, sampleRow(kind, RowReports()), screen: .compact);
    expect(_typedButtons(tester), ['...']);

    await pressKey(tester, LogicalKeyboardKey.tab);
    await _hover(tester, kind);
    expect(_typedButtons(tester), ['...']);
  });
}

void _actionTests(RowKind kind) {
  testWidgets('a click on an action of a hovered ${kind.name} row is reported '
      'once by that action and does not open the item', (tester) async {
    final reports = RowReports();
    await showRow(tester, sampleRow(kind, reports));
    final mouse = await _hover(tester, kind);

    for (final word in _buttons) {
      final place = placeOf(tester, word).center;
      await mouse.moveTo(place);
      await tester.pump();
      await mouse.down(place);
      await mouse.up();
      await tester.pump();
    }

    expect(reports.all, ['Play next', 'Queue', 'more c9']);
  });

  testWidgets('the keyboard goes from the ${kind.name} row through all of its '
      'buttons, and each reports itself once', (tester) async {
    final reports = RowReports();
    await showRow(tester, sampleRow(kind, reports));
    final buttons = [
      if (kind == .artist) ...['play c9', 'shuffle c9'],
      'Play next',
      'Queue',
      'more c9',
    ];

    for (var stop = 0; stop <= buttons.length; stop++) {
      await pressKey(tester, LogicalKeyboardKey.tab);
      await pressKey(tester, LogicalKeyboardKey.enter);
    }

    expect(reports.all.first, 'tap c9');
    expect(reports.all.skip(1), unorderedEquals(buttons));
  });
}

void _openTests(RowKind kind) {
  testWidgets('a dimmed ${kind.name} row, in which nothing can play, still '
      'opens in every way, and its actions are not off', (tester) async {
    final reports = RowReports();
    await showRow(tester, sampleRow(kind, reports));
    final plain = await _inkOfName(tester, kind);
    await showRow(tester, sampleRow(kind, reports, canPlay: false));
    expect(await _inkOfName(tester, kind), lessThan(0.8 * plain));

    await tapWords(tester, kind.sampleName);
    tapSpokenRow(tester, kind.sampleName);
    await pressKey(tester, LogicalKeyboardKey.tab);
    await pressKey(tester, LogicalKeyboardKey.enter);
    expect(reports.all, ['tap c9', 'tap c9', 'tap c9']);

    reports.all.clear();
    await tapWords(tester, 'PLAY NEXT');
    expect(reports.all, ['Play next']);
  });
}

/// How strongly the name is typed.
Future<double> _inkOfName(WidgetTester tester, RowKind kind) async {
  final pixels = await paintedScreen(tester);
  return pixels.inkOn(
    OsmlTokens.dark.color(.background),
    placeOf(tester, kind.sampleName),
  );
}

void _menuTests(RowKind kind) {
  testWidgets('every way to the menu of the ${kind.name} row gives the id and '
      'where the whole row stands on the screen', (tester) async {
    final reports = RowReports();
    await showRow(tester, sampleRow(kind, reports), top: 300);

    await _askForMenu(tester, kind);

    expect(reports.all, _menuReports);
    final place = rowPlace(tester);
    expect((place.left, place.top, place.width), (464, 300, 758));
    for (final (index, anchor) in reports.anchors.indexed) {
      expect(
        anchor,
        rectMoreOrLessEquals(place, epsilon: 0.1),
        reason: '$index: ${reports.all[index]}',
      );
    }
  });

  testWidgets('the ${kind.name} row of a page that wants no menu button has '
      'none, also under a mouse', (tester) async {
    await showRow(tester, sampleRow(kind, RowReports(), hasMore: false));
    await _hover(tester, kind);

    expect(_typedButtons(tester), ['PLAY NEXT', 'QUEUE']);
  });
}

void _pickingTests(RowKind kind) {
  for (final look in TickBoxLook.values) {
    for (final screen in RowScreen.values) {
      testWidgets('the ${kind.name} row has no button while its box is '
          '${look.name}, and a press on it, on the box too, '
          '${look.canBePicked ? 'is one tap' : 'reports nothing'}, '
          '${screen.name}', (tester) async {
        final reports = RowReports();
        await showRow(
          tester,
          sampleRow(kind, reports, canPlay: false, tickBox: look),
          screen: screen,
        );
        await pressKey(tester, LogicalKeyboardKey.tab);
        await _hover(tester, kind);

        expect(_typedButtons(tester), isEmpty);
        expect(buttonPlaces(tester), isEmpty);
        expect(spokenLabels(tester), hasLength(1));
        expect(
          spokenRow(tester, kind.sampleName).flagsCollection.isChecked,
          look.isTicked ? CheckedState.isTrue : CheckedState.isFalse,
        );

        await tapWords(tester, look.sign.characters);
        await tapWords(tester, kind.sampleName);
        expect(reports.all, look.canBePicked ? ['tap c9', 'tap c9'] : isEmpty);
      });
    }
  }
}

void _groundTests(RowKind kind) {
  testWidgets('a ticked ${kind.name} row lies on a ground, a hovered one on a '
      'fainter one, any other on the page', (tester) async {
    final reports = RowReports();
    for (final tickBox in [null, TickBoxLook.empty]) {
      await showRow(tester, sampleRow(kind, reports, tickBox: tickBox));
      expect(await groundOfRow(tester), lessThan(0.005), reason: '$tickBox');
    }

    await showRow(tester, sampleRow(kind, reports, tickBox: .ticked));
    final ticked = await groundOfRow(tester);
    await showRow(tester, sampleRow(kind, reports));
    await _hover(tester, kind);
    final hovered = await groundOfRow(tester);

    expect(hovered, greaterThan(0.02));
    expect(ticked, greaterThan(hovered + 0.02));
  });
}
