import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/round_button.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/pressables.dart';
import '../../helpers/typed_parts.dart';
import 'print_piece.dart';

final _button = find.byType(RoundButton);

void main() {
  setUpAll(loadAppFonts);

  _labelTests();
  _onTests();
  _signTests();
  _ringTests();
}

void _labelTests() {
  test('a round button cannot be made without a spoken label', () {
    const Function make = RoundButton.new;
    RoundButton labelled(String label) =>
        RoundButton(sign: .next, label: label, onTap: () {});

    expect(
      make,
      isA<
        RoundButton Function({
          required OsmlSign sign,
          required String label,
          required VoidCallback onTap,
        })
      >(),
    );
    expect(
      make,
      isNot(
        isA<
          RoundButton Function({
            required OsmlSign sign,
            required VoidCallback onTap,
          })
        >(),
      ),
    );
    expect(() => labelled(''), throwsAssertionError);
  });
}

void _onTests() {
  for (final (:isOn, :name, :ink) in [
    (isOn: true, name: 'that is on', ink: OsmlColor.firstInk),
    (isOn: false, name: 'that is off', ink: OsmlColor.text),
    (isOn: null, name: 'that turns nothing on', ink: OsmlColor.text),
  ]) {
    testWidgets('a round button $name is drawn and spoken as such', (
      tester,
    ) async {
      await showPressables(tester, [
        RoundButton(sign: .repeat, label: 'Repeat', isOn: isOn, onTap: () {}),
      ]);

      // The last print is the one on top.
      final style = textStylesIn(tester, _button).last;
      expect(style.color, OsmlTokens.dark.color(ink));
      expect(
        spokenNode('Repeat'),
        isSemantics(
          isButton: true,
          hasToggledState: isOn != null,
          isToggled: isOn ?? false,
          hasEnabledState: true,
          isEnabled: true,
        ),
      );
    });
  }
}

/// The characters a button with [sign] is typed in, and its size.
Future<(Set<String>, Size)> _shown(
  WidgetTester tester,
  OsmlSign sign,
  RoundButtonSize size, {
  bool isBusy = false,
}) async {
  await showPressables(tester, [
    RoundButton(
      sign: sign,
      label: 'Start',
      size: size,
      isBusy: isBusy,
      onTap: () {},
    ),
  ]);
  return (typedIn(tester, _button).split('').toSet(), tester.getSize(_button));
}

void _signTests() {
  testWidgets('a round button shows its sign, and only the mark while it is '
      'busy, in a target of the same size', (tester) async {
    for (final size in RoundButtonSize.values) {
      for (final sign in [OsmlSign.play, OsmlSign.shuffle]) {
        final reason = '${size.name}, ${sign.name}';
        final (atRest, target) = await _shown(tester, sign, size);
        expect(atRest, sign.characters.split('').toSet(), reason: reason);
        expect(target, const Size.square(48), reason: reason);

        final busy = await _shown(tester, sign, size, isBusy: true);
        expect(busy.$1, {'~'}, reason: reason);
        expect(busy.$2, target, reason: reason);
      }
    }
  });
}

void _ringTests() {
  testWidgets('the ring of a round button has the radius of its size and grows '
      'with the text up to 130%', (tester) async {
    for (final (RoundButtonSize size, radius) in [
      (.small, 14.0),
      (.regular, 18.0),
      (.large, 20.0),
    ]) {
      for (final (textScale, grown) in [(1.0, 1.0), (1.3, 1.3), (2.0, 1.3)]) {
        await pumpPiece(
          tester,
          RoundButton(sign: .next, label: 'Next', size: size, onTap: () {}),
          textScale: textScale,
          tokens: plainInks,
        );

        final ring = (await paintingOf(tester)).boundsOf(yellowInk)!;
        final reason = '${size.name} at $textScale';
        // The marks are typed on the ring, half of each outside it.
        final across = closeTo((2 * radius + 3) * grown, 2.5);
        expect(ring.width, across, reason: reason);
        expect(ring.height, across, reason: reason);
      }
    }
  });
}
