import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/box.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/slab.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/typed_parts.dart';
import 'buttons.dart';
import 'print_piece.dart';

final _button = find.byType(Button);
final _frame = find.byWidgetPredicate((part) => part is Box || part is Slab);

Button _make({
  OsmlSign sign = .more,
  ButtonKind kind = .outlined,
  ButtonSize size = .regular,
  bool enabled = true,
  bool isBusy = false,
}) => Button.signOnly(
  sign: sign,
  label: 'Track menu',
  kind: kind,
  size: size,
  enabled: enabled,
  isBusy: isBusy,
  onTap: () {},
);

void main() {
  setUpAll(loadAppFonts);

  _labelTests();
  _signTests();
  _measureTests();
  _inkTests();
}

void _labelTests() {
  test('a button with only a sign cannot be made without the sign or without '
      'a spoken label', () {
    const Function make = Button.signOnly;

    expect(
      make,
      isA<
        Button Function({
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
          Button Function({required OsmlSign sign, required VoidCallback onTap})
        >(),
      ),
    );
    expect(
      make,
      isNot(
        isA<
          Button Function({required String label, required VoidCallback onTap})
        >(),
      ),
    );
    expect(
      () => Button.signOnly(sign: .more, label: '', onTap: () {}),
      throwsAssertionError,
    );
  });
}

void _signTests() {
  testWidgets('a button with only a sign shows nothing else, and the busy mark '
      'in the middle of its place, in a button of the same size', (
    tester,
  ) async {
    for (final (OsmlSign sign, typed) in [(.more, '...'), (.back, '<')]) {
      for (final kind in ButtonKind.values) {
        for (final textScale in [1.0, 1.3]) {
          final reason = '${sign.name}, ${kind.name} at $textScale';
          final atRest = _make(sign: sign, kind: kind);
          await pumpPiece(tester, atRest, textScale: textScale);
          final size = tester.getSize(_button);
          final signShown = lettersIn(tester, _button);
          expect(signShown.typed, typed, reason: reason);

          final busy = _make(sign: sign, kind: kind, isBusy: true);
          await pumpPiece(tester, busy, textScale: textScale);
          expect(tester.getSize(_button), size, reason: reason);
          final mark = lettersIn(tester, _button);
          expect(mark.typed, '~', reason: reason);
          expect(
            mark.place.center,
            offsetMoreOrLessEquals(signShown.place.center, epsilon: 1),
            reason: reason,
          );
        }
      }
    }
  });

  testWidgets("the '...' of a button is set in the letters of the approved "
      'pages, thinner than a sign beside a label', (tester) async {
    await pumpPiece(tester, _make());

    final style = textStylesIn(tester, _button).single;
    expect(style.fontSize, closeTo(12.66, 0.1));
    expect(style.fontWeight!.value, closeTo(560, 30));
  });
}

void _measureTests() {
  testWidgets('a button with only a sign that is given no size is 44 high and '
      'as wide as the approved ones, and 44 wide for a narrow sign', (
    tester,
  ) async {
    await pumpPiece(tester, _make());
    // The album page has it 50 pixels wide, the player page 48.
    final drawn = tester.getSize(_frame);
    expect(drawn.width, inInclusiveRange(47.9, 50.1));
    expect(drawn.height, 44);

    await pumpPiece(tester, _make(sign: .back));
    expect(tester.getSize(_frame), const Size(44, 44));

    await pumpPiece(tester, _make(), textScale: 1.3);
    expect(tester.getSize(_frame).height, 44);
    final frame = tester.getRect(_frame).shift(-tester.getTopLeft(_button));
    final letters = lettersIn(tester, _button).place;
    expect(letters.left - frame.left, greaterThanOrEqualTo(6));
    expect(frame.right - letters.right, greaterThanOrEqualTo(6));
  });

  testWidgets('a small button with only a sign has smaller letters, a low one '
      'a lower frame, and both keep the ink of a label', (tester) async {
    final letters = <ButtonSize, double>{};
    for (final (ButtonSize size, height) in [
      (.regular, 44.0),
      (.small, 44.0),
      (.low, 36.0),
    ]) {
      await pumpPiece(tester, _make(size: size), tokens: plainInks);

      expect(tester.getSize(_frame).height, height, reason: size.name);
      letters[size] = lettersIn(tester, _button).place.width;
      final painting = await paintingOf(tester);
      // The first ink of this theme.
      expect(painting.boundsOf(blueInk), isNull, reason: size.name);
    }

    expect(letters[ButtonSize.small], lessThan(letters[ButtonSize.regular]!));
    expect(letters[ButtonSize.low], letters[ButtonSize.regular]);
  });
}

/// The ink of a sign and of the frame around it, null where there is none.
typedef _Inks = ({OsmlColor sign, OsmlColor? frame});

void _inkTests() {
  for (final kind in ButtonKind.values) {
    final (_Inks enabled, _Inks disabled) = switch (kind) {
      .primary => (
        (sign: .textInverse, frame: null),
        (sign: .textMuted, frame: .border),
      ),
      .outlined => (
        (sign: .text, frame: .borderStrong),
        (sign: .textMuted, frame: .border),
      ),
      .quiet => (
        (sign: .textMuted, frame: .border),
        (sign: .textDisabled, frame: .border),
      ),
      .destructive => (
        (sign: .error, frame: .error),
        (sign: .textMuted, frame: .border),
      ),
      .textOnly => (
        (sign: .firstInk, frame: null),
        (sign: .textMuted, frame: null),
      ),
    };
    testWidgets('with only a sign, the ${kind.name} button has the inks and '
        'the ground of its kind, also while it is busy, and quieter ones while '
        'it is disabled', (tester) async {
      for (final (button, inks, hasSlab) in [
        (_make(kind: kind), enabled, kind == .primary),
        (_make(kind: kind, isBusy: true), enabled, kind == .primary),
        (_make(kind: kind, enabled: false), disabled, false),
      ]) {
        await pumpPiece(tester, button);

        final reason = 'enabled ${button.enabled}, busy ${button.isBusy}';
        expect(
          {for (final style in textStylesIn(tester, _button)) style.color},
          {OsmlTokens.dark.color(inks.sign)},
          reason: reason,
        );
        expect(
          [
            for (final box in tester.widgetList<Box>(find.byType(Box)))
              box.color,
          ],
          [?inks.frame],
          reason: reason,
        );
        expect(
          find.byType(Slab),
          hasSlab ? findsOneWidget : findsNothing,
          reason: reason,
        );
      }
    });
  }
}
