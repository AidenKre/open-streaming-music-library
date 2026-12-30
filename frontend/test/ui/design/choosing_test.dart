import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/choice_list.dart';
import 'package:frontend/ui/design/tab_strip.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/pressables.dart';
import '../../helpers/typed_parts.dart';
import 'choosing.dart';
import 'print_piece.dart';

/// A part with four things to choose from, of the values 'a' to 'd', which a
/// screen reader calls [labels].
typedef _Chooser = ({
  Axis axis,
  List<String> labels,
  MakeChooser make,
  Matcher Function(String place, {required bool isChosen}) spoken,
});

_Chooser _strip(TabStripLook look) => (
  axis: Axis.horizontal,
  labels: const ['Artists', 'Albums', 'Singles', 'Tracks'],
  make: (chosen, onChosen) => SizedBox(
    width: 480,
    child: TabStrip<String>(
      look: look,
      margin: 14,
      tabs: const [
        StripTab('a', label: 'Artists'),
        StripTab('b', label: 'Albums'),
        StripTab('c', label: 'Singles'),
        StripTab('d', label: 'Tracks'),
      ],
      chosen: chosen,
      onChosen: onChosen,
    ),
  ),
  spoken: (place, {required isChosen}) => isSemantics(
    value: place,
    hasSelectedState: true,
    isSelected: isChosen,
    hasTapAction: true,
  ),
);

final _list = (
  axis: Axis.vertical,
  labels: const [
    'Original\nAs is\nIn use',
    '320 kbps\nAAC',
    '256 kbps\nAAC',
    '128 kbps\nAAC',
  ],
  make: (String? chosen, ValueChanged<String> onChosen) => SizedBox(
    width: 290,
    child: ChoiceList<String>(
      choices: const [
        Choice('a', title: 'Original', detail: 'As is', mark: 'In use'),
        Choice('b', title: '320 kbps', detail: 'AAC'),
        Choice('c', title: '256 kbps', detail: 'AAC'),
        Choice('d', title: '128 kbps', detail: 'AAC'),
      ],
      chosen: chosen,
      onChosen: onChosen,
    ),
  ),
  spoken: (String place, {required bool isChosen}) => isSemantics(
    value: place,
    isInMutuallyExclusiveGroup: true,
    hasCheckedState: true,
    isChecked: isChosen,
    hasTapAction: true,
  ),
);

final _choosers = <String, _Chooser>{
  for (final look in TabStripLook.values)
    'a ${look.name} tab strip': _strip(look),
  'a choice list': _list,
};

void main() {
  setUpAll(loadAppFonts);

  _pressTests();
  _arrowTests();
  _spokenTests();
  _spokenOnIosTests();
  _pressedLookTests();
}

void _pressTests() {
  for (final MapEntry(key: name, value: chooser) in _choosers.entries) {
    testWidgets('$name reports a press on another one once, and none on the '
        'chosen one, by finger, key and screen reader', (tester) async {
      final [first, second, third, fourth] = chooser.labels;
      final reports = await showChooser(
        tester,
        chosen: 'b',
        make: chooser.make,
      );

      await tester.tap(targetNamed(second));
      await tester.pump();
      expect(reports, isEmpty);
      for (var time = 0; time < 2; time++) {
        await tester.tap(targetNamed(third));
        await tester.pump();
      }
      expect(reports, ['c']);

      await pressKey(tester, LogicalKeyboardKey.tab);
      expect(focusedLabel(tester), first);
      await pressKey(tester, LogicalKeyboardKey.space);
      await pressKey(tester, LogicalKeyboardKey.enter);
      expect(reports, ['c', 'a']);

      for (var time = 0; time < 2; time++) {
        tester.semantics.tap(find.semantics.byLabel(fourth));
        await tester.pump();
      }
      expect(reports, ['c', 'a', 'd']);
    });
  }
}

void _arrowTests() {
  for (final MapEntry(key: name, value: chooser) in _choosers.entries) {
    testWidgets('in $name the arrow keys move the focus from one to the next, '
        'stop at both ends and choose nothing', (tester) async {
      final (forward, back) = switch (chooser.axis) {
        .horizontal => (
          LogicalKeyboardKey.arrowRight,
          LogicalKeyboardKey.arrowLeft,
        ),
        .vertical => (LogicalKeyboardKey.arrowDown, LogicalKeyboardKey.arrowUp),
      };
      final [first, second, third, fourth] = chooser.labels;
      // The buttons are where the focus would go from the ends.
      final reports = await showChooser(
        tester,
        chosen: 'b',
        make: (chosen, onChosen) => Flex(
          direction: chooser.axis,
          mainAxisSize: MainAxisSize.min,
          children: [
            Button(label: 'Before', onTap: () {}),
            chooser.make(chosen, onChosen),
            Button(label: 'After', onTap: () {}),
          ],
        ),
      );
      Future<List<String?>> pressFourTimes(LogicalKeyboardKey key) async {
        final focused = <String?>[];
        for (var time = 0; time < 4; time++) {
          await tester.sendKeyEvent(key);
          await tester.pumpAndSettle();
          focused.add(focusedLabel(tester));
        }
        return focused;
      }

      await pressKey(tester, LogicalKeyboardKey.tab);
      expect(focusedLabel(tester), 'Before');
      await pressKey(tester, LogicalKeyboardKey.tab);
      expect(focusedLabel(tester), first);

      expect(await pressFourTimes(forward), [second, third, fourth, fourth]);
      expect(await pressFourTimes(back), [third, second, first, first]);
      expect(reports, isEmpty);
    });
  }
}

void _spokenTests() {
  for (final MapEntry(key: name, value: chooser) in _choosers.entries) {
    testWidgets('a screen reader says of each one in $name whether it is '
        'chosen, its place and how many there are', (tester) async {
      for (final chosen in ['b', null]) {
        await showChooser(tester, chosen: chosen, make: chooser.make);

        expect(spokenLabels(tester), chooser.labels, reason: 'chosen: $chosen');
        for (final (index, (value, place)) in const [
          ('a', '1 of 4'),
          ('b', '2 of 4'),
          ('c', '3 of 4'),
          ('d', '4 of 4'),
        ].indexed) {
          expect(
            spokenNode(chooser.labels[index]),
            chooser.spoken(place, isChosen: value == chosen),
            reason: '$value, chosen: $chosen',
          );
        }
        await tester.pumpWidget(const SizedBox());
      }
    });
  }

  testWidgets('a screen reader finds tabs in a strip and radio buttons in one '
      'group in a list', (tester) async {
    SemanticsNode groupOf(String label) => spokenNode(label).parent!;

    await showChooser(tester, chosen: 'b', make: _strip(.plain).make);
    expect(spokenNode('Albums').getSemanticsData().role, SemanticsRole.tab);
    expect(groupOf('Albums').role, SemanticsRole.tabBar);

    await showChooser(tester, chosen: 'b', make: _list.make);
    expect(groupOf('320 kbps\nAAC').role, SemanticsRole.radioGroup);
  });
}

void _spokenOnIosTests() {
  testWidgets('VoiceOver, which speaks only of a selected part, finds the '
      'chosen row of a list selected and no other', (tester) async {
    for (final (chosen, selected) in const [
      ('c', [false, false, true, false]),
      (null, [false, false, false, false]),
    ]) {
      await showChooser(tester, chosen: chosen, make: _list.make);
      for (final (index, label) in _list.labels.indexed) {
        expect(
          spokenNode(label),
          isSemantics(hasSelectedState: true, isSelected: selected[index]),
          reason: '$label, chosen: $chosen',
        );
      }
      await tester.pumpWidget(const SizedBox());
    }
  });
}

void _pressedLookTests() {
  for (final MapEntry(key: name, value: chooser) in _choosers.entries) {
    testWidgets('$name looks different while one in it is pressed', (
      tester,
    ) async {
      await pumpPiece(tester, chooser.make('b', (_) {}), width: 480);
      final atRest = await paintingOf(tester);
      final finger = await tester.startGesture(
        tester.getCenter(targetNamed(chooser.labels[2])),
      );
      await tester.pump(kPressTimeout);
      expect((await paintingOf(tester)).looksLike(atRest), isFalse);

      await finger.cancel();
      await tester.pumpAndSettle();
      expect((await paintingOf(tester)).looksLike(atRest), isTrue);
    });
  }
}
