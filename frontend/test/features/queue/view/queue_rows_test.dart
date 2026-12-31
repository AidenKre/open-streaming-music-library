import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/queue/queue_viewmodel.dart';
import 'package:frontend/ui/common/playing_bars.dart';
import 'package:frontend/ui/common/row_ground.dart';
import 'package:frontend/ui/design/display.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/spaced_capitals.dart';

import '../../../helpers/mouse.dart';
import '../../../helpers/pressables.dart';
import '../../../ui/common/track_row_stage.dart' show spokenRow;
import '../../../ui/design/buttons.dart' show buttonNamed;
import 'queue_stage.dart';

void main() {
  _edgeTests();
  _wordTests();
  _placementTests();
  _removeTests();
  _focusTests();
  _focusStaysTests();
  _pressTests();
  _hoverTests();
  _positionTests();
}

/// The texts inside the row called [title], from left to right.
List<String> _typedOn(WidgetTester tester, String title) => [
  for (final text in tester.widgetList<RichText>(
    find.descendant(of: rowOf(title), matching: find.byType(RichText)),
  ))
    text.text.toPlainText(),
];

void _wordTests() {
  testWidgets('a row to come says its place, title, artist and length and has '
      'only the x, and one that has played has no place', (tester) async {
    await QueueStage(
      tester,
      queueWith(played: 1, place: const QueuePlace(0, 0)),
    ).show();

    expect(_typedOn(tester, 'Song 2'), ['1', 'Song 2', 'Bo', '3:05', 'x']);
    expect(_typedOn(tester, 'Song 4'), ['3', 'Song 4', 'Bo', '3:05', 'x']);
    expect(_typedOn(tester, 'Song 0'), ['Song 0', 'Bo', '3:05', 'x']);
  });

  testWidgets(
    'the row that the state marks as next is spoken as that, wherever '
    'it stands',
    (tester) async {
      final state = queueOf([
        queueRow(0, current: 0),
        for (var index = 1; index < 4; index++)
          queueRow(index, current: 0, canPlay: false),
        queueRow(4, current: 0, isNext: true),
      ], place: const QueuePlace(0, 0));
      await QueueStage(tester, state).show();

      expect(spokenRow(tester, 'Song 4').label, contains('Next'));
      expect(spokenRow(tester, 'Song 1').label, isNot(contains('Next')));
    },
  );

  testWidgets('what is not known of a track is left out', (tester) async {
    final state = queueOf([
      queueRow(0, current: 0),
      queueRow(1, current: 0, artist: null, length: null),
    ], place: const QueuePlace(0, 0));
    await QueueStage(tester, state).show();

    expect(_typedOn(tester, 'Song 1'), ['1', 'Song 1', 'x']);
  });

  for (final (count, length, line) in const [
    (5, Duration(minutes: 28), '5 tracks  ·  28 min'),
    (1, Duration(seconds: 61), '1 track  ·  1 min'),
    (300, Duration(minutes: 1205), '300 tracks  ·  20 h 5 min'),
    (5, null, '5 tracks'),
    (0, Duration.zero, null),
  ]) {
    testWidgets('the head of $count tracks in $length says $line', (
      tester,
    ) async {
      await QueueStage(
        tester,
        queueWith(added: 0, source: count, queuedLength: length),
      ).show();

      expect(find.bySemanticsLabel('Queue'), findsOneWidget);
      expect(
        find.textContaining('track'),
        line == null ? findsNothing : findsOneWidget,
      );
      if (line != null) expect(find.text(line), findsOneWidget);
    });
  }
}

void _placementTests() {
  for (final placement in QueuePlacement.values) {
    final hasBlock = placement != .player;
    testWidgets('in the ${placement.name} the current track has '
        '${hasBlock ? 'a block' : 'no block'} of its own', (tester) async {
      final state = hasBlock
          ? queueWith(played: 1, place: const QueuePlace(0, 0))
          // The rows as the view model gives them to the player.
          : queueOf([
              queueRow(2, current: 1, heading: 'Added by you (3)'),
              for (var i = 3; i < 5; i++) queueRow(i, current: 1),
            ]);
      await QueueStage(
        tester,
        state,
        placement: placement,
      ).show(window: placement == .docked ? wideWindow : compactWindow);

      double top(Finder finder) => tester.getTopLeft(finder).dy;
      final first = top(rowOf('Song 2'));
      final added = top(find.bySemanticsLabel(RegExp('^Added by you')));
      expect(added, lessThan(first));
      expect(rowOf('Song 1'), findsNothing);
      expect(find.byType(PlayingBars), hasBlock ? findsOne : findsNothing);
      if (!hasBlock) return;
      expect(removeOf('Song 1'), findsNothing);
      final block = top(find.bySemanticsLabel('Now playing'));
      expect(block, greaterThan(top(rowOf('Song 0'))));
      expect(block, lessThan(top(find.text('1:48 / 3:05'))));
      expect(top(find.text('1:48 / 3:05')), lessThan(added));
    });
  }

  testWidgets('Clear stands beside the first heading of what was added, and '
      'only while there is something to clear', (tester) async {
    const headings = [
      'From Air · in order (2)',
      'Added by you (2)',
      'From Air · in order (3)',
      'Added by you (4)',
    ];
    final state = queueOf([
      queueRow(2, current: 0, isAddedByHand: true),
      for (final (index, heading) in headings.indexed)
        queueRow(
          index + 3,
          current: 0,
          heading: heading,
          isAddedByHand: index.isOdd,
        ),
    ], place: const QueuePlace(0, 0));
    final stage = QueueStage(tester, state);
    await stage.show();
    await tester.tap(buttonNamed('Clear'));
    expect(stage.commands.calls, ['clear']);
    expect(
      tester.getCenter(buttonNamed('Clear')).dy,
      closeTo(
        tester.getCenter(find.bySemanticsLabel('Added by you (2)')).dy,
        1,
      ),
    );

    stage.hand(queueWith(added: 0));
    await tester.pump();
    expect(buttonNamed('Clear'), findsNothing);
  });
}

void _removeTests() {
  for (final (name, press) in [
    ('a finger', (WidgetTester tester) => tester.tap(removeOf('Song 3'))),
    (
      'a mouse',
      (WidgetTester tester) =>
          tester.tap(removeOf('Song 3'), kind: PointerDeviceKind.mouse),
    ),
    (
      'the keyboard',
      (WidgetTester tester) async {
        await _focus(tester, 'Song 3');
        await pressKey(tester, LogicalKeyboardKey.enter);
      },
    ),
  ]) {
    testWidgets('the x pressed with $name takes out the entry of its row, and '
        'is no tap on the row', (tester) async {
      final stage = QueueStage(tester, queueWith());
      await stage.show();
      await press(tester);
      await tester.pump();
      expect(stage.commands.calls, ['remove ${entryAt(3)}']);
    });
  }
}

/// The focus of the x of the row called [title]; null without such a row.
FocusNode? _focusOf(String title) {
  final sign = find.descendant(
    of: rowOf(title),
    matching: find.byWidgetPredicate(
      (widget) => widget is Sign && widget.sign == .close,
    ),
  );
  final element = sign.evaluate().firstOrNull;
  return element == null ? null : Focus.of(element);
}

/// Puts the keyboard focus on the x of the row called [title].
Future<void> _focus(WidgetTester tester, String title) async {
  _focusOf(title)!.requestFocus();
  await tester.pump();
}

/// The title of the row whose x has the keyboard focus.
String? _focused(WidgetTester tester) => [
  for (var index = 0; index < 8; index++)
    if (_focusOf('Song $index')?.hasPrimaryFocus ?? false) 'Song $index',
].singleOrNull;

void _focusTests() {
  for (final (removed, next) in [(3, 'Song 4'), (5, 'Song 4'), (0, 'Song 2')]) {
    testWidgets('once the x of row $removed has taken it out, the focus is on '
        'the x of $next', (tester) async {
      const place = QueuePlace(0, 0);
      final all = queueWith(played: 1, added: 0, source: 4, place: place);
      final stage = QueueStage(tester, all);
      await stage.show();
      await _focus(tester, 'Song $removed');
      await pressKey(tester, LogicalKeyboardKey.enter);
      expect(_focused(tester), 'Song $removed', reason: 'it is still there');

      stage.hand(
        queueOf([
          for (final row in all.rows)
            if (row.entryId != entryAt(removed)) row,
        ], place: place),
      );
      await tester.pump();
      await tester.pump();
      expect(_focused(tester), next);
    });
  }
}

void _focusStaysTests() {
  testWidgets('a row that got the focus takes it once, and not when it is '
      'scrolled back into view', (tester) async {
    const place = QueuePlace(0, 0);
    final all = queueWith(added: 0, source: 60, place: place);
    final stage = QueueStage(tester, all);
    await stage.show();
    await _focus(tester, 'Song 1');
    await pressKey(tester, LogicalKeyboardKey.enter);
    stage.hand(
      queueOf([
        for (final row in all.rows)
          if (row.entryId != entryAt(1)) row,
      ], place: place),
    );
    await tester.pump();
    await tester.pump();
    expect(_focused(tester), 'Song 2');

    for (final offset in [2000.0, 0.0]) {
      stage.scroll.jumpTo(offset);
      await tester.pump();
      _focusOf('Song 2')?.unfocus();
      await tester.pump();
    }
    expect(_focused(tester), isNull);
  });
}

void _pressTests() {
  testWidgets('a tap plays from the entry of its row, also of one that cannot '
      'play', (tester) async {
    final stage = QueueStage(tester, queueWith(canPlay: false));
    await stage.show();
    await tester.tap(find.text('Song 3', findRichText: true));
    expect(stage.commands.calls, ['tap ${entryAt(3)}']);
  });

  // The current track, a row that has played and one to come.
  for (final (index, title) in [(1, 'Song 1'), (0, 'Song 0'), (3, 'Song 3')]) {
    testWidgets('the menu of $title opens by a long press, a right-click, its '
        'key and the action of a screen reader', (tester) async {
      final stage = QueueStage(
        tester,
        queueWith(played: 1, place: const QueuePlace(0, 0)),
      );
      await stage.show();
      final text = find.text(title, findRichText: true);
      await tester.longPress(text);
      await rightClickAt(tester, tester.getCenter(text));
      Focus.of(tester.element(text)).requestFocus();
      await tester.pump();
      await pressShiftF10(tester);
      _moreActions(tester, title);

      expect(stage.commands.calls, [
        startsWith('long press ${entryAt(index)} Rect'),
        startsWith('right click ${entryAt(index)} Rect'),
        startsWith('right click ${entryAt(index)} Rect'),
        startsWith('long press ${entryAt(index)} Rect'),
      ]);
    });
  }
}

void _moreActions(WidgetTester tester, String title) {
  final node = tester.getSemantics(find.text(title, findRichText: true).first);
  node.owner!.performAction(
    node.id,
    SemanticsAction.customAction,
    CustomSemanticsAction.getIdentifier(
      const CustomSemanticsAction(label: 'More actions'),
    ),
  );
}

void _hoverTests() {
  testWidgets('a mouse over a row on a wide layout only highlights it', (
    tester,
  ) async {
    final stage = QueueStage(tester, queueWith(), placement: .docked);
    await stage.show(window: wideWindow);
    RowEmphasis emphasis() => tester
        .widget<RowGround>(
          find.descendant(
            of: rowOf('Song 3'),
            matching: find.byType(RowGround),
          ),
        )
        .emphasis;
    expect(emphasis(), RowEmphasis.none);
    final typed = _typedOn(tester, 'Song 3');

    final mouse = await mouseAt(tester, tester.getCenter(rowOf('Song 3')));
    addTearDown(mouse.removePointer);
    await tester.pump();
    expect(emphasis(), RowEmphasis.faint);
    expect(_typedOn(tester, 'Song 3'), typed);
    expect(find.textContaining('Play next'), findsNothing);
    expect(find.textContaining('+ Queue'), findsNothing);
  });
}

void _positionTests() {
  testWidgets('as the track plays only its position is drawn anew', (
    tester,
  ) async {
    final stage = QueueStage(tester, queueWith());
    await stage.show();
    final row = tester.widget(rowOf('Song 1'));
    stage.playTo(const Duration(minutes: 2, seconds: 5));
    await tester.pump();

    expect(find.text('2:05 / 3:05'), findsOneWidget);
    expect(tester.widget(rowOf('Song 1')), same(row));
  });

  testWidgets('of a track of unknown length only the position is shown', (
    tester,
  ) async {
    final state = queueOf([
      queueRow(0, current: 0, length: null),
    ], place: const QueuePlace(0, 0));
    await QueueStage(tester, state).show();
    expect(find.text('1:48'), findsOneWidget);
  });
}

void _edgeTests() {
  testWidgets('the title, the line of what is to come and the headings of the '
      'tab begin at the same left edge', (tester) async {
    await QueueStage(tester, queueWith(source: 5)).show();
    final edge = tester.getTopLeft(find.byType(Display)).dx;
    final line = find.text('7 tracks  \u00b7  28 min');
    expect(tester.getTopLeft(line).dx, closeTo(edge, 0.1));
    for (final heading in ['Now playing', 'Added by you (2)']) {
      final words = find.widgetWithText(SpacedCapitals, heading.toUpperCase());
      expect(tester.getTopLeft(words).dx, closeTo(edge, 0.1), reason: heading);
    }
  });
}
