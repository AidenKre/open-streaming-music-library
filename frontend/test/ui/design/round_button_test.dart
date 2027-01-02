import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/round_button.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/pressables.dart';
import '../../helpers/tints.dart';
import '../../helpers/typed_parts.dart';
import 'print_piece.dart';

final _button = find.byType(RoundButton);

void main() {
  setUpAll(loadAppFonts);

  _labelTests();
  _onTests();
  _openTests();
  _signTests();
  _heldTests();
  _speakerTests();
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

void _openTests() {
  for (final (isOpen, ink) in [
    (true, OsmlColor.firstInk),
    (false, OsmlColor.text),
  ]) {
    testWidgets('a round button that opens something is drawn and spoken as '
        '${isOpen ? 'open' : 'closed'}, and not as on or off', (tester) async {
      await showPressables(tester, [
        RoundButton(
          sign: .speaker,
          label: 'Volume',
          isOpen: isOpen,
          onTap: () {},
        ),
      ]);

      expect(
        textStylesIn(tester, _button).map((style) => style.color),
        contains(OsmlTokens.dark.color(ink)),
      );
      expect(
        spokenNode('Volume'),
        isSemantics(
          isButton: true,
          hasExpandedState: true,
          isExpanded: isOpen,
          hasToggledState: false,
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

void _heldTests() {
  testWidgets('a held round button is tinted up to its ring, also where it is '
      'given more room', (tester) async {
    for (final (size, room, ring) in const [
      (RoundButtonSize.miniPlayer, Size(44, 44), 26.0),
      (RoundButtonSize.small, Size(46, 44), 28.0),
      (RoundButtonSize.regular, Size(48, 48), 36.0),
    ]) {
      await showPressables(tester, [
        SizedBox.fromSize(
          size: room,
          child: RoundButton(
            sign: .previous,
            label: 'Start',
            size: size,
            onTap: () {},
          ),
        ),
      ]);

      final finger = await tester.startGesture(tester.getCenter(_button));
      await tester.pump(kPressTimeout);

      expect(tintsIn(tester, _button), [Size.square(ring)], reason: size.name);
      await finger.cancel();
      await tester.pump();
    }
  });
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

  testWidgets('the signs of a round button are wider from each size to the '
      'next, from that of the mini player on', (tester) async {
    expect(RoundButtonSize.values.first, RoundButtonSize.miniPlayer);
    for (final sign in [OsmlSign.pause, OsmlSign.next]) {
      var before = 0.0;
      for (final size in RoundButtonSize.values) {
        await _shown(tester, sign, size);
        final width = tester.getSize(find.byType(Sign)).width;
        expect(width, greaterThan(before), reason: '${size.name} ${sign.name}');
        before = width;
      }
    }
  });
}

/// How many marks the ring of a button with [sign] is typed in.
Future<int> _ringMarks(
  WidgetTester tester,
  OsmlSign sign,
  RoundButtonSize size,
) async {
  await _shown(tester, sign, size);
  final ring = find.descendant(
    of: _button,
    matching: find.byWidgetPredicate(
      (widget) => widget is CustomPaint && widget.painter != null,
    ),
  );
  final canvas = TestRecordingCanvas();
  tester.widget<CustomPaint>(ring).painter!.paint(canvas, tester.getSize(ring));
  return canvas.invocations
      .where((call) => call.invocation.memberName == #drawParagraph)
      .length;
}

void _speakerTests() {
  testWidgets('the speaker is as large in a large round button as in a regular '
      'one, and its ring is typed in more marks than that of another sign', (
    tester,
  ) async {
    final signs = <Size>{};
    for (final size in [RoundButtonSize.regular, RoundButtonSize.large]) {
      final others = await _ringMarks(tester, .next, size);
      final marks = await _ringMarks(tester, .speaker, size);
      expect(marks, greaterThan(others), reason: size.name);
      signs.add(tester.getSize(find.byType(Sign)));
    }
    expect(signs, hasLength(1));
  });
}

/// The radius of the ring around a sign that is not a main one.
double _radiusOf(RoundButtonSize size) => switch (size) {
  .miniPlayer => 13,
  .small => 14,
  .regular => 18,
  .large => 20,
};

/// A sign that is not a main one and a main one, each with the ink of its ring
/// and how much larger the radius of the ring is.
const _ringSigns = <(OsmlSign, InkTest, double)>[
  (.next, yellowInk, 0),
  (.pause, greenInk, 1),
];

/// The size of the ring in [ink] that a button with [sign] is drawn with.
Future<Size> _ringOf(
  WidgetTester tester,
  OsmlSign sign,
  InkTest ink,
  RoundButtonSize size, {
  double textScale = 1,
  double largestRingScale = double.infinity,
}) async {
  await pumpPiece(
    tester,
    RoundButton(
      sign: sign,
      label: 'Start',
      size: size,
      largestRingScale: largestRingScale,
      onTap: () {},
    ),
    textScale: textScale,
    tokens: plainInks,
  );
  return (await paintingOf(tester)).boundsOf(ink)!.size;
}

void _ringTests() {
  testWidgets('the ring of a round button has the radius of its size, a pixel '
      'more around a main sign, and grows with the text up to 130%', (
    tester,
  ) async {
    for (final (sign, ink, larger) in _ringSigns) {
      for (final size in RoundButtonSize.values) {
        for (final (textScale, grown) in [(1.0, 1.0), (1.3, 1.3), (2.0, 1.3)]) {
          final ring = await _ringOf(
            tester,
            sign,
            ink,
            size,
            textScale: textScale,
          );

          final reason = '${size.name} ${sign.name} at $textScale';
          // The marks are typed on the ring, half of each outside it.
          final radius = _radiusOf(size) + larger;
          final across = closeTo((2 * radius + 3) * grown, 2.5);
          expect(ring.width, across, reason: reason);
          expect(ring.height, across, reason: reason);
        }
      }
    }
  });

  testWidgets('the ring of a round button grows with the text no further than '
      'it may', (tester) async {
    for (final (sign, ink) in const [
      (OsmlSign.play, greenInk),
      (OsmlSign.shuffle, yellowInk),
    ]) {
      final plain = await _ringOf(tester, sign, ink, .regular);
      for (final (textScale, grown) in [(1.0, 1.0), (1.3, 1.15)]) {
        final ring = await _ringOf(
          tester,
          sign,
          ink,
          .regular,
          textScale: textScale,
          largestRingScale: 1.15,
        );

        final reason = '${sign.name} at $textScale';
        // Whole pixels are counted.
        expect(ring.width, closeTo(plain.width * grown, 2), reason: reason);
        expect(ring.height, closeTo(plain.height * grown, 2), reason: reason);
      }
    }
  });

  testWidgets('the rings of a round button are wider from each size to the '
      'next', (tester) async {
    for (final (sign, ink, _) in _ringSigns) {
      var before = 0.0;
      for (final size in RoundButtonSize.values) {
        final ring = await _ringOf(tester, sign, ink, size);
        final reason = '${size.name} ${sign.name}';
        expect(ring.width, greaterThanOrEqualTo(before + 1), reason: reason);
        before = ring.width;
      }
    }
  });
}
