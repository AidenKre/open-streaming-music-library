import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/chip.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/pressables.dart';
import '../../helpers/typed_parts.dart';
import 'buttons.dart';
import 'print_piece.dart';

final _chip = find.byType(Chip);

void main() {
  setUpAll(loadAppFonts);

  _labelTests();
  _stateTests();
  _pressTests();
  _countTests();
  _sizeTests();
}

void _labelTests() {
  test('a chip cannot be made without a label', () {
    const Function make = Chip.new;
    Chip labelled(String label) =>
        Chip(label: label, isChosen: true, onTap: () {});

    expect(
      make,
      isA<
        Chip Function({
          required String label,
          required bool isChosen,
          required VoidCallback onTap,
        })
      >(),
    );
    expect(
      make,
      isNot(
        isA<
          Chip Function({required bool isChosen, required VoidCallback onTap})
        >(),
      ),
    );
    expect(() => labelled(''), throwsAssertionError);
  });
}

void _stateTests() {
  for (final (:isChosen, :enabled, :typed, :boxInk, :labelInk) in [
    (
      isChosen: true,
      enabled: true,
      typed: '[√]Downloaded',
      boxInk: OsmlColor.firstInk,
      labelInk: OsmlColor.text,
    ),
    (
      isChosen: false,
      enabled: true,
      typed: '[]Downloaded',
      boxInk: OsmlColor.textMuted,
      labelInk: OsmlColor.textMuted,
    ),
    (
      isChosen: true,
      enabled: false,
      typed: '[√]Downloaded',
      boxInk: OsmlColor.textDisabled,
      labelInk: OsmlColor.textDisabled,
    ),
    (
      isChosen: false,
      enabled: false,
      typed: '[]Downloaded',
      boxInk: OsmlColor.textDisabled,
      labelInk: OsmlColor.textDisabled,
    ),
  ]) {
    testWidgets('a chip that is ${isChosen ? 'chosen' : 'not chosen'} and '
        '${enabled ? 'enabled' : 'disabled'} is drawn and spoken as such', (
      tester,
    ) async {
      await showPressables(tester, [
        Chip(
          label: 'Downloaded',
          isChosen: isChosen,
          enabled: enabled,
          onTap: () {},
        ),
      ]);

      expect(typedIn(tester, _chip), typed);
      expect(
        {for (final style in textStylesIn(tester, _chip)) style.color},
        {OsmlTokens.dark.color(boxInk), OsmlTokens.dark.color(labelInk)},
      );
      expect(
        textStylesIn(tester, _chip).first.color,
        OsmlTokens.dark.color(boxInk),
      );
      expect(spokenLabels(tester), ['Downloaded']);
      expect(
        spokenNode('Downloaded'),
        isSemantics(
          hasCheckedState: true,
          isChecked: isChosen,
          hasEnabledState: true,
          isEnabled: enabled,
          hasTapAction: enabled,
        ),
      );
    });
  }
}

void _pressTests() {
  testWidgets('a chip reports a press by finger, key and screen reader and '
      'stays as it is until it is told, and a disabled one is passed over', (
    tester,
  ) async {
    final presses = <String>[];
    Chip chip(String label, {bool enabled = true}) => Chip(
      key: ValueKey(label),
      label: label,
      isChosen: false,
      enabled: enabled,
      onTap: () => presses.add(label),
    );
    await showPressables(tester, [
      chip('Waiting'),
      chip('Failed', enabled: false),
      chip('Done'),
    ]);

    await tester.tap(named('Waiting'));
    await tester.tap(named('Failed'));
    await tester.tap(named('Done'));
    expect(presses, ['Waiting', 'Done']);

    presses.clear();
    for (var i = 0; i < 2; i++) {
      await pressKey(tester, LogicalKeyboardKey.tab);
      await pressKey(tester, LogicalKeyboardKey.space);
    }
    expect(presses, ['Waiting', 'Done']);

    presses.clear();
    tester.semantics.tap(find.semantics.byLabel('Done'));
    await tester.pump();
    expect(presses, ['Done']);
    expect(spokenNode('Done'), isSemantics(isChecked: false));
    expect(typedIn(tester, named('Done')), '[]Done');
  });

  testWidgets('a chip looks different while it is pressed', (tester) async {
    await pumpPiece(
      tester,
      Chip(label: 'Downloaded', isChosen: false, onTap: () {}),
      width: 390,
    );
    final atRest = await paintingOf(tester);
    final finger = await tester.startGesture(tester.getCenter(_chip));
    await tester.pump(kPressTimeout);
    expect((await paintingOf(tester)).looksLike(atRest), isFalse);

    await finger.cancel();
    await tester.pump();
    expect((await paintingOf(tester)).looksLike(atRest), isTrue);
  });
}

void _countTests() {
  testWidgets('a chip shows and speaks its count, also none, and leaves out '
      'one that is not known', (tester) async {
    for (final (count, typed, spoken) in [
      (12, '[]Waiting12', 'Waiting 12'),
      (0, '[]Waiting0', 'Waiting 0'),
      (null, '[]Waiting', 'Waiting'),
    ]) {
      await showPressables(tester, [
        Chip(label: 'Waiting', isChosen: false, count: count, onTap: () {}),
      ]);

      expect(typedIn(tester, _chip), typed);
      expect(spokenLabels(tester), [spoken]);
    }
  });
}

void _sizeTests() {
  testWidgets('a chip is typed from the left of its room and larger with the '
      'text, up to 130%', (tester) async {
    final places = <double, Rect>{};
    for (final scale in [1.0, 1.3, 2.0]) {
      await pumpPiece(
        tester,
        SizedBox(
          width: 178,
          child: Chip(label: 'Downloaded', isChosen: true, onTap: () {}),
        ),
        width: 390,
        textScale: scale,
      );
      places[scale] = lettersIn(tester, _chip).place;
    }

    expect(places[1.0]!.left, closeTo(6, 1));
    expect(places[1.3]!.left, closeTo(6, 1));
    expect(places[1.3]!.width, greaterThan(places[1.0]!.width * 1.2));
    expect(places[1.3]!.right, lessThanOrEqualTo(178));
    expect(places[2.0], places[1.3]);
  });
}
