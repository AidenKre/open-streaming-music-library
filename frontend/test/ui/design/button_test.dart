import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/button_face.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/slab.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/pressables.dart';
import '../../helpers/typed_parts.dart';
import 'buttons.dart';
import 'print_piece.dart';

const _place = ValueKey('place');
final _shown = find.byKey(_place);

/// Lays [button] out on a page [page] pixels wide, in at most [room] of it.
Future<void> _lay(
  WidgetTester tester,
  Widget button, {
  double page = 390,
  double room = double.infinity,
  double textScale = 1,
}) => pumpPiece(
  tester,
  OsmlLayoutBuilder(
    builder: (_, _) => Align(
      alignment: Alignment.topLeft,
      child: ConstrainedBox(
        key: _place,
        constraints: BoxConstraints(maxWidth: room),
        child: button,
      ),
    ),
  ),
  width: page,
  textScale: textScale,
);

void main() {
  setUpAll(loadAppFonts);

  _labelTests();
  _pressTests();
  _spokenTests();
  _lookTests();
  _inkTests();
  _widthTests();
  _toldWidthTests();
  _sizeTests();
  _busyMarkTests();
  _sizeLookTests();
  _focusTests();
  _roomTests();
}

void _labelTests() {
  test('a button cannot be made without a label', () {
    const Function make = Button.new;
    Button labelled(String label) => Button(label: label, onTap: () {});

    expect(
      make,
      isA<
        Button Function({required String label, required VoidCallback onTap})
      >(),
    );
    expect(make, isNot(isA<Button Function({required VoidCallback onTap})>()));
    expect(() => labelled(''), throwsAssertionError);
  });
}

void _pressTests() {
  for (final MapEntry(key: name, value: make) in everyButton.entries) {
    testWidgets('the $name button reports each press by finger, key and screen '
        'reader, none while it is busy or disabled, and again after that', (
      tester,
    ) async {
      var reports = 0;
      Future<void> show({bool enabled = true, bool isBusy = false}) =>
          showPressables(tester, [
            KeyedSubtree(
              key: _place,
              child: make(
                enabled: enabled,
                isBusy: isBusy,
                onTap: () => reports++,
              ),
            ),
          ]);
      Future<int> press() async {
        reports = 0;
        await tester.tap(_shown);
        await pressKey(tester, LogicalKeyboardKey.tab);
        await pressKey(tester, LogicalKeyboardKey.space);
        await pressKey(tester, LogicalKeyboardKey.enter);
        return reports;
      }

      await show();
      expect(await press(), 3);
      tester.semantics.tap(find.semantics.byLabel('Play next'));
      expect(reports, 4);

      await show(isBusy: true);
      expect(await press(), 0, reason: 'busy');
      await show();
      expect(await press(), 3, reason: 'no longer busy');

      await show(enabled: false);
      expect(await press(), 0, reason: 'disabled');
      await show(enabled: false, isBusy: true);
      expect(await press(), 0, reason: 'disabled and busy');
    });
  }
}

void _spokenTests() {
  for (final MapEntry(key: name, value: make) in everyButton.entries) {
    testWidgets('a screen reader finds the $name button by its label, as it is '
        'written, and whether it is off', (tester) async {
      for (final (:enabled, :isBusy) in [
        (enabled: true, isBusy: false),
        (enabled: false, isBusy: false),
        (enabled: true, isBusy: true),
      ]) {
        await showPressables(tester, [make(enabled: enabled, isBusy: isBusy)]);

        final isOn = enabled && !isBusy;
        final reason = 'enabled $enabled, busy $isBusy';
        expect(spokenLabels(tester), ['Play next'], reason: reason);
        expect(
          spokenNode('Play next'),
          isSemantics(
            isButton: true,
            hasEnabledState: true,
            isEnabled: isOn,
            hasTapAction: isOn,
          ),
          reason: reason,
        );
      }
    });
  }

  testWidgets('a screen reader hears nothing of the signs of a button', (
    tester,
  ) async {
    for (final isBusy in [false, true]) {
      await showPressables(tester, [
        Button(
          label: 'Year',
          sign: .sort,
          opensMenu: true,
          isBusy: isBusy,
          onTap: () {},
        ),
      ]);

      expect(spokenLabels(tester), ['Year'], reason: 'busy $isBusy');
    }
  });
}

void _lookTests() {
  for (final MapEntry(key: name, value: make) in everyButton.entries) {
    testWidgets('the $name button looks different at rest, pressed, busy and '
        'disabled, and as before once it is let go', (tester) async {
      Future<Painting> painted(Widget button) async {
        await _lay(tester, button);
        return paintingOf(tester);
      }

      final atRest = await painted(make());
      final finger = await tester.startGesture(tester.getCenter(_shown));
      await tester.pump(kPressTimeout);
      final pressed = await paintingOf(tester);
      await finger.cancel();
      await tester.pump();
      expect((await paintingOf(tester)).looksLike(atRest), isTrue);

      final looks = {
        'at rest': atRest,
        'pressed': pressed,
        'busy': await painted(make(isBusy: true)),
        'disabled': await painted(make(enabled: false)),
      };
      _expectAllDifferent(looks);
    });
  }
}

void _expectAllDifferent(Map<String, Painting> looks) {
  for (final MapEntry(key: one, value: look) in looks.entries) {
    final same = [
      for (final MapEntry(key: other, value: otherLook) in looks.entries)
        if (look.looksLike(otherLook)) other,
    ];
    expect(same, [one]);
  }
}

/// The colours [button] types its letters and signs in.
Future<Set<Color?>> _inksOf(WidgetTester tester, Widget button) async {
  await _lay(tester, button);
  return {for (final style in textStylesIn(tester, _shown)) style.color};
}

void _inkTests() {
  for (final kind in ButtonKind.values) {
    final (:enabled, :disabled) = buttonInks(kind);
    testWidgets('the ${kind.name} button is in the ink of its kind, a disabled '
        'one in a quieter one, and only a primary one has a slab', (
      tester,
    ) async {
      const color = OsmlTokens.dark;
      for (final sign in [null, OsmlSign.close]) {
        Button make({bool enabled = true, bool isBusy = false}) => Button(
          label: 'Delete',
          kind: kind,
          sign: sign,
          enabled: enabled,
          isBusy: isBusy,
          onTap: () {},
        );

        final slabs = kind == .primary ? findsOneWidget : findsNothing;
        expect(await _inksOf(tester, make()), {color.color(enabled.label)});
        expect(find.byType(Slab), slabs);
        expect(await _inksOf(tester, make(isBusy: true)), {
          color.color(enabled.label),
        });
        expect(find.byType(Slab), slabs);
        expect(await _inksOf(tester, make(enabled: false)), {
          color.color(disabled.label),
        });
        expect(find.byType(Slab), findsNothing);
      }
    });
  }

  testWidgets("the sign of a small button and the 'v' of a menu are in the "
      'first ink where the label is in the ink of text', (tester) async {
    for (final (kind, enabled, inks) in [
      (ButtonKind.outlined, true, {OsmlColor.text, OsmlColor.firstInk}),
      (ButtonKind.outlined, false, {OsmlColor.textMuted}),
      (ButtonKind.primary, true, {OsmlColor.textInverse}),
      (ButtonKind.quiet, true, {OsmlColor.textMuted}),
      (ButtonKind.destructive, true, {OsmlColor.error}),
    ]) {
      final colours = {for (final ink in inks) OsmlTokens.dark.color(ink)};
      final reason = '${kind.name}, enabled $enabled';
      final small = Button(
        label: 'Select',
        kind: kind,
        size: .small,
        sign: .unticked,
        enabled: enabled,
        onTap: () {},
      );
      expect(await _inksOf(tester, small), colours, reason: reason);
      final menu = Button(
        label: 'Year',
        kind: kind,
        opensMenu: true,
        enabled: enabled,
        onTap: () {},
      );
      expect(await _inksOf(tester, menu), colours, reason: reason);
    }
  });
}

/// How wide the approved pages have buttons that are as
/// wide as their label needs.
final _drawnWidths = [
  (
    label: 'Back',
    kind: ButtonKind.quiet,
    size: ButtonSize.regular,
    sign: OsmlSign.back,
    menu: false,
    page: 390.0,
    width: 95.8,
  ),
  (
    label: 'Review tags',
    kind: ButtonKind.primary,
    size: ButtonSize.regular,
    sign: null,
    menu: false,
    page: 1280.0,
    width: 133.4,
  ),
  (
    label: 'Download album',
    kind: ButtonKind.outlined,
    size: ButtonSize.small,
    sign: OsmlSign.download,
    menu: false,
    page: 390.0,
    width: 153.2,
  ),
  (
    label: 'Download album',
    kind: ButtonKind.outlined,
    size: ButtonSize.small,
    sign: OsmlSign.download,
    menu: false,
    page: 1280.0,
    width: 163.4,
  ),
  (
    label: 'Recently added',
    kind: ButtonKind.outlined,
    size: ButtonSize.regular,
    sign: null,
    menu: true,
    page: 390.0,
    width: 168.0,
  ),
  (
    label: 'Change',
    kind: ButtonKind.textOnly,
    size: ButtonSize.regular,
    sign: OsmlSign.forward,
    menu: false,
    page: 390.0,
    width: 81.0,
  ),
];

void _widthTests() {
  testWidgets('a button that is given no size is as wide as its label needs, '
      'a small one a little wider on a wide page', (tester) async {
    for (final (:label, :kind, :size, :sign, :menu, :page, :width)
        in _drawnWidths) {
      await _lay(
        tester,
        Button(
          label: label,
          kind: kind,
          size: size,
          sign: sign,
          opensMenu: menu,
          onTap: () {},
        ),
        page: page,
      );

      final reason = '$label at $page';
      expect(tester.getSize(_shown).width, closeTo(width, 4), reason: reason);
      expect(tester.getSize(_shown).height, 48, reason: reason);
    }
  });
}

void _toldWidthTests() {
  testWidgets('a button tells how wide it is where its label has room for one '
      'line, before it is laid out', (tester) async {
    Button drawn(String label, OsmlSign? sign, {bool menu = false}) =>
        Button(label: label, sign: sign, opensMenu: menu, onTap: () {});
    final buttons = [
      for (final (:label, :kind, :size, :sign, :menu, page: _, width: _)
          in _drawnWidths)
        Button(
          label: label,
          kind: kind,
          size: size,
          sign: sign,
          opensMenu: menu,
          onTap: () {},
        ),
      for (final sign in OsmlSign.values) ...[
        drawn('Queue', sign),
        drawn('Queue', sign, menu: true),
        Button.signOnly(sign: sign, label: 'Queue', onTap: () {}),
      ],
    ];
    for (final button in buttons) {
      for (final page in [390.0, 1280.0]) {
        for (final textScale in [1.0, 1.3]) {
          await _lay(tester, button, page: page, textScale: textScale);

          expect(
            button.widthAt(
              tester.element(find.byType(ButtonFace)),
              OsmlLayout.forWidth(page),
            ),
            moreOrLessEquals(tester.getSize(_shown).width, epsilon: 0.1),
            reason:
                '${button.label}, ${button.sign}, menu: ${button.opensMenu}, '
                'at $page and $textScale',
          );
        }
      }
    }
  });
}

void _sizeTests() {
  testWidgets('a busy button is as large as at rest and has its mark in the '
      'place of the sign, or before the label', (tester) async {
    for (final kind in ButtonKind.values) {
      for (final (sign, menu, busy) in [
        (null, false, '~DELETE'),
        (OsmlSign.close, false, '~DELETE'),
        (OsmlSign.shuffle, false, '~DELETE'),
        (OsmlSign.back, false, '~DELETE'),
        (OsmlSign.closeDown, false, '~DELETE'),
        (OsmlSign.forward, false, 'DELETE~'),
        (OsmlSign.closeRight, false, 'DELETE~'),
        (null, true, '~DELETEV'),
      ]) {
        Button make({required bool isBusy}) => Button(
          label: 'Delete',
          kind: kind,
          sign: sign,
          opensMenu: menu,
          isBusy: isBusy,
          onTap: () {},
        );
        final reason = '${kind.name}, $sign, menu $menu';
        await _lay(tester, make(isBusy: false));
        final atRest = tester.getSize(_shown);
        await _lay(tester, make(isBusy: true));

        expect(
          tester.getSize(_shown),
          within(distance: 0.01, from: atRest),
          reason: reason,
        );
        final typed = lettersIn(tester, _shown).typed;
        expect(typed.toUpperCase(), busy, reason: reason);
      }
    }
  });

  testWidgets('the label and the signs of every button grow with the text up '
      'to 130%', (tester) async {
    for (final MapEntry(key: name, value: make) in <String, MakeButton>{
      ...everyButton,
      'menu': ({enabled = true, isBusy = false, onTap}) =>
          Button(label: 'Year', sign: .sort, opensMenu: true, onTap: () {}),
    }.entries) {
      final sizes = <double, List<Size>>{};
      for (final scale in [1.0, 1.3, 2.0]) {
        await _lay(tester, make(), textScale: scale);
        sizes[scale] = textSizesIn(tester, _shown);
      }

      for (final (index, size) in sizes[1.0]!.indexed) {
        expect(sizes[1.3]![index].width, greaterThan(size.width), reason: name);
      }
      expect(sizes[2.0], sizes[1.3], reason: name);
    }
  });
}

void _busyMarkTests() {
  testWidgets('the busy mark of a framed button stays inside it and clear of '
      'the label where the sides are narrow', (tester) async {
    for (final (room, textScale) in [
      (100.0, 1.0),
      (100.0, 1.3),
      (112.7, 1.0),
      (112.7, 1.3),
    ]) {
      for (final kind in ButtonKind.values) {
        Button make({required bool isBusy}) => Button(
          label: 'Play next',
          kind: kind,
          isBusy: isBusy,
          onTap: () {},
        );
        final reason = '${kind.name} in $room at $textScale';
        final atRest = make(isBusy: false);
        await _lay(tester, atRest, room: room, textScale: textScale);
        if (buttonGround.evaluate().isEmpty) continue;
        final size = tester.getSize(_shown);
        final busy = make(isBusy: true);
        await _lay(tester, busy, room: room, textScale: textScale);
        expect(tester.getSize(_shown), size, reason: reason);

        final lines = linesOf(tester, _shown);
        final mark = lines.singleWhere((line) => line.text == '~').rect;
        final inside = Offset.zero & size;
        expect(inside.expandToInclude(mark), inside, reason: reason);
        final label = lines.where((line) => line.text != '~');
        final left = label.map((line) => line.rect.left).reduce(math.min);
        expect(mark.right, lessThanOrEqualTo(left + 0.1), reason: reason);
      }
    }
  });
}

/// What [button] types, in which styles, and how large it is.
Future<({String typed, List<TextStyle> styles, Size size})> _settingOf(
  WidgetTester tester,
  Widget button, {
  required double page,
}) async {
  await _lay(tester, button, page: page);
  return (
    typed: typedIn(tester, _shown),
    styles: textStylesIn(tester, _shown),
    size: tester.getSize(_shown),
  );
}

void _sizeLookTests() {
  testWidgets('a framed button looks different in every size', (tester) async {
    for (final page in [390.0, 1280.0]) {
      final looks = <String, Painting>{};
      for (final size in ButtonSize.values) {
        final button = Button(
          label: 'Select',
          size: size,
          sign: .unticked,
          onTap: () {},
        );
        await _lay(tester, button, page: page);
        looks['${size.name} at $page'] = await paintingOf(tester);
      }
      _expectAllDifferent(looks);
    }
  });

  testWidgets('a button without a frame, or with a menu, is set the same in '
      'every size', (tester) async {
    for (final page in [390.0, 1280.0]) {
      for (final (kind, menu) in [
        (ButtonKind.textOnly, false),
        for (final kind in ButtonKind.values) (kind, true),
      ]) {
        final looks = [
          for (final size in ButtonSize.values)
            await _settingOf(
              tester,
              Button(
                label: 'Year',
                kind: kind,
                size: size,
                sign: .sort,
                opensMenu: menu,
                onTap: () {},
              ),
              page: page,
            ),
        ];

        final reason = '${kind.name}, menu $menu, at $page';
        for (final look in looks.skip(1)) {
          expect(look.typed, looks.first.typed, reason: reason);
          expect(look.styles, looks.first.styles, reason: reason);
          expect(look.size, looks.first.size, reason: reason);
        }
      }
    }
  });
}

void _focusTests() {
  testWidgets('the focus ring of a button without a frame runs outside its '
      'letters and takes no room', (tester) async {
    final button = Button(label: 'Play next', kind: .textOnly, onTap: () {});
    await showPressables(tester, [button]);
    final atRest = tester.getRect(find.byWidget(button));
    await pressKey(tester, LogicalKeyboardKey.tab);

    expect(tester.getRect(find.byWidget(button)), atRest);
    final ring = await boundsOf(tester, OsmlTokens.dark.color(.firstInk));
    // The line is 2 pixels wide.
    expect(ring!.deflate(2).left, lessThan(atRest.left - 1));
    expect(ring.deflate(2).right, greaterThan(atRest.right + 1));
  });
}

void _roomTests() {
  testWidgets('a label that is longer than its room goes on in more lines, '
      'and the button grows with it and cuts none of it', (tester) async {
    for (final kind in ButtonKind.values) {
      for (final (label, sign, menu, room) in [
        ('Shuffle downloaded', OsmlSign.shuffle, false, 218.0),
        ('Play next', null, false, 100.0),
        ('Import as separate track', null, false, 120.0),
        ('Date added to the library', null, true, 130.0),
      ]) {
        final button = Button(
          label: label,
          kind: kind,
          sign: sign,
          opensMenu: menu,
          onTap: () {},
        );
        await _lay(tester, button, room: room, textScale: 1.3);

        final reason = '${kind.name}, $label';
        expect(tester.takeException(), isNull, reason: reason);
        final size = tester.getSize(_shown);
        expect(size.width, lessThanOrEqualTo(room), reason: reason);
        final lines = linesOf(tester, _shown);
        final inside = (Offset.zero & size).inflate(0.1);
        for (final line in lines) {
          expect(inside.expandToInclude(line.rect), inside, reason: reason);
        }
        final words = lines.map((line) => line.text).join(' ').toLowerCase();
        for (final word in label.toLowerCase().split(' ')) {
          expect(words, contains(word), reason: reason);
        }
      }
    }
  });
}
