import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/round_button.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/pressables.dart';
import '../../helpers/typed_parts.dart';

final _button = find.byType(RoundButton);

void main() {
  setUpAll(loadAppFonts);

  _labelTests();
  _onTests();
  _signTests();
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
