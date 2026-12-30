import 'dart:ui' show CheckedState;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/common/track_row.dart';
import 'package:frontend/ui/design/tick_box.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/mouse.dart';
import '../../helpers/pressables.dart';
import '../../helpers/typed_parts.dart';
import 'track_row_stage.dart';

/// A row that reports all it can. Its id is nowhere in its title.
TrackRow _row(
  RowReports reports, {
  bool canPlay = true,
  TickBoxLook? tickBox,
  bool offersDownload = false,
}) => TrackRow(
  id: 't7',
  title: 'Salt Line',
  length: const Duration(minutes: 3, seconds: 21),
  canPlay: canPlay,
  tickBox: tickBox,
  onTap: reports.tap,
  onLongPress: reports.longPress,
  onRightClick: reports.rightClick,
  onMore: reports.more,
  onDownload: offersDownload ? reports.download : null,
);

/// Asks the row for its menu in every way there is.
Future<void> _askForMenu(WidgetTester tester) async {
  final middle = rowPlace(tester).center;
  await tester.longPressAt(middle);
  await rightClickAt(tester, middle);
  await tapWords(tester, '...');
  askSpokenRowForMoreActions(tester, 'Salt Line');
  await pressKey(tester, LogicalKeyboardKey.tab);
  await pressKey(tester, LogicalKeyboardKey.contextMenu);
  await pressShiftF10(tester);
  await dropFocus(tester);
}

/// What it reports for [_askForMenu].
const _menuReports = [
  'long press t7',
  'right-click t7',
  'more t7',
  'long press t7',
  'right-click t7',
  'right-click t7',
];

/// Presses the row in every way there is.
Future<void> _pressRow(WidgetTester tester) async {
  await tester.tapAt(placeOf(tester, 'Salt Line').center);
  await tester.tapAt(rowPlace(tester).center);
  tapSpokenRow(tester, 'Salt Line');
  await pressKey(tester, LogicalKeyboardKey.tab);
  await pressKey(tester, LogicalKeyboardKey.enter);
  await dropFocus(tester);
}

void main() {
  setUpAll(loadAppFonts);

  _tapTests();
  _menuTests();
  _noMenuTests();
  _removedTests();
  _cannotPlayTests();
  _tickTests();
  _groundTests();
}

void _tapTests() {
  testWidgets('a tap, a key and a screen reader each report the id of the row '
      'once', (tester) async {
    final reports = RowReports();
    await showRow(tester, _row(reports));

    await _pressRow(tester);

    expect(reports.all, ['tap t7', 'tap t7', 'tap t7', 'tap t7']);
  });

  testWidgets('a press is a tap until it is a long one, and never both', (
    tester,
  ) async {
    final reports = RowReports();
    await showRow(tester, _row(reports));
    final middle = rowPlace(tester).center;

    final short = await tester.startGesture(middle);
    await tester.pump(kLongPressTimeout - const Duration(milliseconds: 1));
    await short.up();
    await tester.pump(kLongPressTimeout);
    expect(reports.all, ['tap t7']);

    reports.all.clear();
    final long = await tester.startGesture(middle);
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 1));
    expect(reports.all, ['long press t7'], reason: 'the finger is still down');
    await long.up();
    await tester.pump();
    expect(reports.all, ['long press t7']);
  });
}

void _menuTests() {
  for (final screen in RowScreen.values) {
    testWidgets('every way to the menu gives the id and where the whole row '
        'stands on the screen, ${screen.name}', (tester) async {
      final reports = RowReports();
      await showRow(tester, _row(reports), screen: screen);

      await _askForMenu(tester);
      expect(reports.all, _menuReports);
      final before = rowPlace(tester);
      expect((before.left, before.top), (screen.left, 120));
      expect(before.width, screen.width);
      for (final (index, anchor) in reports.anchors.indexed) {
        expect(
          anchor,
          rectMoreOrLessEquals(before, epsilon: 0.1),
          reason: '$index: ${reports.all[index]}',
        );
      }

      // As after the list has scrolled.
      reports.anchors.clear();
      await showRow(tester, _row(reports), screen: screen, top: 300);
      await _askForMenu(tester);
      expect(reports.anchors, hasLength(_menuReports.length));
      for (final anchor in reports.anchors) {
        expect(
          anchor,
          rectMoreOrLessEquals(before.translate(0, 180), epsilon: 0.1),
        );
      }
    });
  }
}

void _noMenuTests() {
  for (final alwaysShowsMore in [true, false]) {
    testWidgets(
      'a row whose page wants no menu button never has one, and its menu '
      'still opens, always shown: $alwaysShowsMore',
      (tester) async {
        final reports = RowReports();
        await showRow(
          tester,
          TrackRow(
            id: 't7',
            title: 'Salt Line',
            actions: [reports.action('Play next')],
            alwaysShowsMore: alwaysShowsMore,
            onTap: reports.tap,
            onLongPress: reports.longPress,
            onRightClick: reports.rightClick,
          ),
        );
        expect(typedOnRow(tester), 'Salt Line');

        final mouse = await mouseAt(tester, rowPlace(tester).center);
        await tester.pump();
        expect(typedOnRow(tester), contains('PLAY NEXT'));
        expect(typedOnRow(tester), isNot(contains('...')));
        await mouse.removePointer();
        await tester.pump();

        await tester.longPressAt(rowPlace(tester).center);
        await rightClickAt(tester, rowPlace(tester).center);
        askSpokenRowForMoreActions(tester, 'Salt Line');
        expect(reports.all, [
          'long press t7',
          'right-click t7',
          'long press t7',
        ]);
      },
    );
  }

  testWidgets(
    'a row without a menu has no menu button and offers a screen reader '
    'none',
    (tester) async {
      final reports = RowReports();
      await showRow(
        tester,
        TrackRow(id: 't7', title: 'Salt Line', onTap: reports.tap),
      );

      expect(typedOnRow(tester), 'Salt Line');
      expect(offersMoreActions(spokenRow(tester, 'Salt Line')), isFalse);
      await rightClickAt(tester, rowPlace(tester).center);
      expect(reports.all, isEmpty);
    },
  );
}

void _removedTests() {
  for (final (what, words, buttons) in [
    ('it is pressed', 'Salt Line', kPrimaryButton),
    ('it is right-clicked', 'Salt Line', kSecondaryButton),
    ('its menu button is pressed', '...', kPrimaryButton),
    ('its Download is pressed', 'Download', kPrimaryButton),
  ]) {
    testWidgets('a row that is removed while $what reports '
        'nothing', (tester) async {
      final reports = RowReports();
      await showRow(tester, _row(reports, offersDownload: true));

      final press = await tester.startGesture(
        placeOf(tester, words).center,
        buttons: buttons,
      );
      await tester.pump(kPressTimeout);
      await showRow(tester, null);
      await tester.pump(kLongPressTimeout);
      await press.up();
      await tester.pump(kLongPressTimeout);

      expect(tester.takeException(), isNull);
      expect(reports.all, isEmpty);
    });
  }
}

void _cannotPlayTests() {
  testWidgets('a track that cannot play now is dimmed and reports no tap, but '
      'its menu opens in every way', (tester) async {
    final reports = RowReports();
    await showRow(tester, _row(reports));
    final plain = await _inkOfTitle(tester);
    await showRow(tester, _row(reports, canPlay: false));

    expect(await _inkOfTitle(tester), lessThan(0.8 * plain));
    await _pressRow(tester);
    expect(reports.all, isEmpty);
    await _askForMenu(tester);
    expect(reports.all, _menuReports);
  });
}

/// How strongly the title is typed.
Future<double> _inkOfTitle(WidgetTester tester) async {
  final pixels = await paintedScreen(tester);
  return pixels.inkOn(
    OsmlTokens.dark.color(.background),
    placeOf(tester, 'Salt Line'),
  );
}

void _tickTests() {
  for (final look in TickBoxLook.values) {
    final (:box, :isTicked, :canBePicked) = switch (look) {
      .ticked => (box: '[√]', isTicked: true, canBePicked: true),
      .empty => (box: '[ ]', isTicked: false, canBePicked: true),
      .unpickable => (box: '[-]', isTicked: false, canBePicked: false),
    };
    for (final canPlay in [true, false]) {
      testWidgets('a press on a row whose box is ${look.name}, on the box too, '
          '${canBePicked ? 'is one tap' : 'reports nothing'}, can play: '
          '$canPlay', (tester) async {
        final reports = RowReports();
        await showRow(tester, _row(reports, canPlay: canPlay, tickBox: look));

        expect(typedOnRow(tester), '$box Salt Line 3:21');
        await tapWords(tester, box);
        await _pressRow(tester);
        expect(reports.all, canBePicked ? List.filled(5, 'tap t7') : isEmpty);
      });
    }

    testWidgets('a screen reader finds a row whose box is ${look.name} as one '
        'item, ${isTicked ? 'ticked' : 'not ticked'}', (tester) async {
      await showRow(tester, _row(RowReports(), tickBox: look));

      expect(spokenLabels(tester), hasLength(1));
      final spoken = spokenRow(tester, 'Salt Line');
      expect(spoken.label, contains('3:21'));
      expect(
        spoken.flagsCollection.isChecked,
        isTicked ? CheckedState.isTrue : CheckedState.isFalse,
      );
    });
  }

  testWidgets('a row that cannot be picked is dimmed', (tester) async {
    await showRow(tester, _row(RowReports(), tickBox: .empty));
    final plain = await _inkOfTitle(tester);
    await showRow(tester, _row(RowReports(), tickBox: .unpickable));

    expect(await _inkOfTitle(tester), lessThan(0.8 * plain));
  });
}

void _groundTests() {
  testWidgets('a ticked row lies on a ground, a hovered one on a fainter one, '
      'any other on the page', (tester) async {
    final reports = RowReports();
    for (final tickBox in [null, TickBoxLook.empty, TickBoxLook.unpickable]) {
      await showRow(tester, _row(reports, tickBox: tickBox));
      expect(await groundOfRow(tester), lessThan(0.005), reason: '$tickBox');
    }

    await showRow(tester, _row(reports, tickBox: .ticked));
    final ticked = await groundOfRow(tester);

    await showRow(tester, _row(reports));
    final mouse = await mouseAt(tester, rowPlace(tester).center);
    addTearDown(mouse.removePointer);
    await tester.pump();
    final hovered = await groundOfRow(tester);

    expect(hovered, greaterThan(0.02));
    expect(ticked, greaterThan(hovered + 0.02));
  });
}
