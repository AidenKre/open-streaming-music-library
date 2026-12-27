import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/common/row_action.dart';
import 'package:frontend/ui/common/select_bar.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/sign.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/typed_parts.dart';
import '../design/buttons.dart';
import '../design/print_piece.dart';
import 'select_bar_samples.dart';

final _shown = find.byType(SelectBar);

Future<void> _show(
  WidgetTester tester,
  SelectBar bar, {
  double width = 390,
  double textScale = 1,
}) => pumpPiece(
  tester,
  OsmlLayoutBuilder(
    builder: (_, _) => Align(alignment: Alignment.topLeft, child: bar),
  ),
  width: width,
  textScale: textScale,
);

void _ignore() {}

void _ignorePlace(Rect _) {}

RowAction _action(String label, {OsmlSign? sign}) =>
    RowAction(label: label, sign: sign, onTap: _ignore);

final _delete = _action('Delete 9,999 downloads', sign: .close);
const _quality = (spokenLabel: 'Quality', onTap: _ignorePlace);

SelectBar _bar({
  int count = 3,
  String? selectedText,
  String? secondLine,
  String? offReason,
  List<RowAction> actions = samplePlayActions,
  SelectBarMenu? menu,
  RowAction? destructive,
}) => SelectBar(
  count: count,
  selectedText: selectedText,
  secondLine: secondLine,
  offReason: offReason,
  actions: actions,
  menu: menu,
  destructive: destructive,
  exit: .cancel,
  onExit: _ignore,
);

/// The lines that the bar types.
List<String> _typed(WidgetTester tester) => [
  for (final line in linesOf(tester, _shown)) line.text,
];

/// Where each button of the bar stands, by its label and from the top left
/// corner of the bar.
Map<String, Rect> _buttonsOf(WidgetTester tester) => {
  for (final button in tester.widgetList<Button>(
    find.descendant(of: _shown, matching: find.byType(Button)),
  ))
    button.label: tester
        .getRect(find.byWidget(button))
        .shift(-tester.getTopLeft(_shown)),
};

void main() {
  setUpAll(loadAppFonts);

  _pressTests();
  _menuTests();
  _spokenTests();
  _textTests();
  _reasonTests();
  _middleTests();
  _lineTests();
}

void _pressTests() {
  testWidgets('with nothing selected the actions are off and the last button '
      'works, with either word; with one selected all work but one that is off '
      'by itself', (tester) async {
    const labels = [
      'Play',
      'Play next',
      'Queue',
      'Quality',
      'Delete 1 download',
    ];
    for (final (exit, word) in [
      (SelectBarExit.cancel, 'Cancel'),
      (SelectBarExit.clear, 'Clear'),
    ]) {
      for (final count in [0, 1]) {
        final reports = <String>[];
        RowAction action(String label, {bool enabled = true}) => RowAction(
          label: label,
          enabled: enabled,
          onTap: () => reports.add(label),
        );
        await _show(
          tester,
          SelectBar(
            count: count,
            actions: [
              action('Play'),
              action('Play next', enabled: false),
              action('Queue'),
            ],
            menu: (
              spokenLabel: 'Quality',
              onTap: (_) => reports.add('Quality'),
            ),
            destructive: action('Delete 1 download'),
            exit: exit,
            onExit: () => reports.add('exit'),
          ),
        );

        for (final label in [...labels, word]) {
          await tester.tap(buttonNamed(label));
        }
        expect(reports, [
          if (count > 0) ...['Play', 'Queue', 'Quality', 'Delete 1 download'],
          'exit',
        ], reason: '$word with $count selected');
      }
    }
  });
}

void _menuTests() {
  testWidgets('a press on the button that opens a menu tells where that button '
      'stands on the screen', (tester) async {
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1400, 400);
    for (final width in [390.0, 1280.0]) {
      final places = <Rect>[];
      await _show(
        tester,
        _bar(menu: (spokenLabel: 'Quality', onTap: places.add)),
        width: width,
      );

      final quality = buttonNamed('Quality');
      await tester.tap(quality);
      expect(places, [tester.getRect(quality)], reason: 'at $width');
    }
  });
}

void _spokenTests() {
  testWidgets('a screen reader is told what is selected when it changes, and '
      'nothing else of the bar', (tester) async {
    int? node;
    for (final (count, text, spoken) in [
      (0, null, '0 selected'),
      (1, null, '1 selected'),
      (1204, null, '1,204 selected'),
      (7, '3 albums + 4 tracks', '3 albums + 4 tracks'),
      (8, '4 albums + 4 tracks', '4 albums + 4 tracks'),
    ]) {
      await _show(
        tester,
        _bar(
          count: count,
          selectedText: text,
          secondLine: 'Albums',
          menu: _quality,
        ),
      );

      expect(
        spokenLabels(tester),
        unorderedEquals([
          spoken,
          'Albums',
          'Play',
          'Play next',
          'Queue',
          'Quality',
          'Cancel',
        ]),
      );
      final told = spokenNode(spoken);
      expect(told, isSemantics(isLiveRegion: true));
      expect(spokenNode('Albums'), isSemantics(isLiveRegion: false));
      expect(told.id, node ??= told.id, reason: 'a new item is no change');
    }
  });
}

void _textTests() {
  testWidgets('what is selected goes on in more lines and is never cut, and '
      'the second line is cut after one but spoken whole', (tester) async {
    const selected = '12 artists + 34 albums + 56 singles + 1,204 tracks';
    const second = 'The Long Way Home from the Harbour at Night';
    for (final textScale in [1.0, 1.3]) {
      await _show(
        tester,
        _bar(count: 1306, selectedText: selected, secondLine: second),
        textScale: textScale,
      );

      final reason = 'at $textScale';
      final typed = _typed(tester);
      expect(typed.join(' '), contains(selected), reason: reason);
      expect(typed, isNot(contains(selected)), reason: reason);
      expect(typed.where(second.contains), [
        startsWith('The Long'),
      ], reason: reason);
      expect(typed, isNot(contains(second)), reason: reason);
      expect(spokenLabels(tester), containsAll([selected, second]));
      expectLinesFit(tester, _shown, name: 'the bar $reason');
      _expectButtonsClearOfTexts(tester, ['12 artists', 'The Long']);
    }
  });
}

void _reasonTests() {
  testWidgets('why the actions are off stands whole under the other texts, on '
      'as many lines as it needs', (tester) async {
    const reason = 'Unavailable until the server answers';
    for (final width in [320.0, 1280.0]) {
      await _show(
        tester,
        _bar(secondLine: 'Salt and Signal', offReason: reason),
        width: width,
      );
      final lines = _typed(tester);
      expect(
        lines.skip(lines.indexOf('Salt and Signal') + 1).join(' '),
        startsWith(reason),
        reason: '$width wide',
      );
      final texts = tester.getRect(find.text(reason));
      for (final MapEntry(key: label, value: button) in _buttonsOf(
        tester,
      ).entries) {
        expect(
          button.shift(tester.getTopLeft(_shown)).overlaps(texts),
          isFalse,
          reason: '$label, $width wide',
        );
      }
    }
  });
}

void _middleTests() {
  testWidgets('without a second line the number stands beside the middle of '
      'the last button', (tester) async {
    for (final width in [390.0, 1280.0]) {
      await _show(tester, _bar(), width: width);

      final number = linesOf(
        tester,
        _shown,
      ).singleWhere((line) => line.text == '3 selected');
      expect(
        number.rect.center.dy,
        closeTo(_buttonsOf(tester)['Cancel']!.center.dy, 3),
        reason: 'at $width',
      );
    }
  });
}

/// Checks that the lines that begin with [beginnings] lie under no button.
void _expectButtonsClearOfTexts(WidgetTester tester, List<String> beginnings) {
  final lines = linesOf(tester, _shown);
  for (final beginning in beginnings) {
    final line = lines.singleWhere((line) => line.text.startsWith(beginning));
    for (final MapEntry(key: label, value: place) in _buttonsOf(
      tester,
    ).entries) {
      expect(
        place.overlaps(line.rect.deflate(1)),
        isFalse,
        reason: '"${line.text}" and $label',
      );
    }
  }
}

void _lineTests() {
  testWidgets('with the text at 130% the buttons go on in more lines, in their '
      'order and with no label broken or cut, and beside a menu on compact '
      'already at 100%', (tester) async {
    const three = samplePlayActions;
    final four = [...three, _action('Download')];
    for (final (width, textScale, actions, menu, destructive) in [
      (390.0, 1.3, three, null, null),
      (390.0, 1.0, three, _quality, null),
      (390.0, 1.3, three, _quality, null),
      (390.0, 1.3, four, null, null),
      (390.0, 1.3, three, null, _delete),
      (1000.0, 1.3, three, null, _delete),
      (1000.0, 1.3, four, null, _delete),
    ]) {
      await _show(
        tester,
        _bar(
          secondLine: 'Albums',
          actions: actions,
          menu: menu,
          destructive: destructive,
        ),
        width: width,
        textScale: textScale,
      );

      final inOrder = [...actions, ?destructive];
      final reason =
          '${inOrder.length} actions${menu == null ? '' : ' and a menu'} at '
          '$width and $textScale';
      expect(tester.takeException(), isNull, reason: reason);
      expect(
        _typed(tester),
        containsAll([
          '3 selected',
          for (final action in inOrder) action.label.toUpperCase(),
        ]),
        reason: reason,
      );
      expectLinesFit(tester, _shown, name: 'the bar with $reason');
      _expectButtonsClearOfTexts(tester, ['3 selected', 'Albums']);
      _expectInOrder(tester, inOrder, reason: reason);
      if (width == 1000) {
        _expectRoomForTexts(tester, 200 * textScale, reason: reason);
      }
    }
  });

  testWidgets('what cannot be undone has a line of its own under all actions '
      'on a compact bar, and stands between them and the last button on a wide '
      'one', (tester) async {
    final bar = _bar(menu: _quality, destructive: _delete);
    await _show(tester, bar);
    final onCompact = _buttonsOf(tester);
    final delete = onCompact.remove(_delete.label)!;
    expect(delete.left, closeTo(16, 0.1));
    expect(delete.right, closeTo(374, 0.1));
    for (final MapEntry(key: label, value: place) in onCompact.entries) {
      expect(place.bottom, lessThan(delete.top), reason: label);
    }

    await _show(tester, bar, width: 1280);
    final onWide = _buttonsOf(tester);
    expect({for (final place in onWide.values) place.top}, hasLength(1));
    final fromLeft = onWide.keys.toList()
      ..sort((a, b) => onWide[a]!.left.compareTo(onWide[b]!.left));
    expect(fromLeft, [
      'Play',
      'Play next',
      'Queue',
      'Quality',
      'Delete 9,999 downloads',
      'Cancel',
    ]);
  });
}

/// Checks that the first [room] pixels from the left end of the texts are clear
/// of buttons.
void _expectRoomForTexts(
  WidgetTester tester,
  double room, {
  required String reason,
}) {
  final texts = linesOf(tester, _shown).map((line) => line.rect.left);
  final buttons = _buttonsOf(tester).values.map((place) => place.left);
  expect(
    buttons.reduce(math.min) - texts.reduce(math.min),
    greaterThanOrEqualTo(room),
    reason: reason,
  );
}

/// Checks that the buttons of [actions] stand in the bar in their order, in
/// more than one line, and that none lies over another.
void _expectInOrder(
  WidgetTester tester,
  List<RowAction> actions, {
  required String reason,
}) {
  final places = _buttonsOf(tester);
  final bar = Offset.zero & tester.getSize(_shown);
  for (final MapEntry(key: label, value: place) in places.entries) {
    expect(bar.expandToInclude(place), bar, reason: '$label of $reason');
    for (final other in places.entries) {
      if (other.key == label) continue;
      expect(
        place.overlaps(other.value),
        isFalse,
        reason: '$label and ${other.key} of $reason',
      );
    }
  }

  final inOrder = [for (final action in actions) places[action.label]!];
  expect({for (final place in inOrder) place.top}.length, greaterThan(1));
  for (final (index, place) in inOrder.indexed.skip(1)) {
    final before = inOrder[index - 1];
    expect(
      place.top >= before.bottom ||
          place.top == before.top && place.left >= before.right,
      isTrue,
      reason: '${actions[index].label} of $reason',
    );
  }
}
