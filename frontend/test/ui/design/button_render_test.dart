import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/box.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/chip.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/round_button.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/slab.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/osml_app.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/render_capture.dart';
import 'approved_buttons.dart';
import 'buttons.dart';

/// The states of a sheet. The focused one is the first, which the keyboard
/// comes to.
enum _State { focused, enabled, pressed, busy, disabled }

typedef _MakePart = Widget Function(_State state);

/// The [parts] of a sheet and the [states] it shows each of them in.
typedef _Sheet = ({List<_State> states, List<_MakePart> parts});

_Sheet _inEveryState(List<_MakePart> parts) =>
    (states: _State.values, parts: parts);

final _sheets = <String, _Sheet>{
  for (final kind in ButtonKind.values)
    'button_${kind.name}': _inEveryState([
      _button(kind, 'Play next'),
      _button(kind, 'Year', opensMenu: true),
      for (final size in ButtonSize.values)
        _button(kind, 'Sort', sign: .sort, size: size),
    ]),
  'button_sign_only': _inEveryState([
    for (final kind in ButtonKind.values) _signOnly(kind, .more),
    _signOnly(.quiet, .back),
    _signOnly(.outlined, .more, size: .small),
    _signOnly(.outlined, .more, size: .low),
  ]),
  'button_round': _inEveryState([
    _round(.previous, .small),
    _round(.pause, .small),
    _round(.next, .regular),
    _round(.play, .regular),
    _round(.shuffle, .large),
    _round(.repeat, .large, isOn: true),
  ]),
  'chip': (
    // It is never busy.
    states: [.focused, .enabled, .pressed, .disabled],
    parts: [
      for (final isChosen in [true, false])
        for (final count in [null, 12])
          (state) => Chip(
            label: count == null ? 'Downloaded' : 'Done',
            isChosen: isChosen,
            count: count,
            enabled: state != .disabled,
            onTap: () {},
          ),
    ],
  ),
};

_MakePart _button(
  ButtonKind kind,
  String label, {
  OsmlSign? sign,
  bool opensMenu = false,
  ButtonSize size = .regular,
}) =>
    (state) => Button(
      label: label,
      kind: kind,
      size: size,
      sign: sign,
      opensMenu: opensMenu,
      enabled: state != .disabled,
      isBusy: state == .busy,
      onTap: () {},
    );

_MakePart _signOnly(
  ButtonKind kind,
  OsmlSign sign, {
  ButtonSize size = .regular,
}) =>
    (state) => Button.signOnly(
      sign: sign,
      label: sign.name,
      kind: kind,
      size: size,
      enabled: state != .disabled,
      isBusy: state == .busy,
      onTap: () {},
    );

_MakePart _round(OsmlSign sign, RoundButtonSize size, {bool? isOn}) =>
    (state) => RoundButton(
      sign: sign,
      label: sign.name,
      size: size,
      isOn: isOn,
      enabled: state != .disabled,
      isBusy: state == .busy,
      onTap: () {},
    );

/// The parts of a sheet in a row for each state, below its name.
class _StateSheet extends StatelessWidget {
  const _StateSheet(this.sheet);

  final _Sheet sheet;

  @override
  Widget build(BuildContext context) {
    final osml = context.osml;
    return OsmlLayoutBuilder(
      builder: (_, _) => Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: .start,
          children: [
            for (final state in sheet.states) ...[
              OsmlTextScaleCap(
                child: Text(
                  state.name,
                  style: osml
                      .type(.label)
                      .copyWith(color: osml.color(.textMuted)),
                ),
              ),
              Wrap(
                key: ValueKey(state),
                spacing: 14,
                children: [for (final make in sheet.parts) make(state)],
              ),
              const SizedBox(height: 10),
            ],
          ],
        ),
      ),
    );
  }
}

void main() {
  setUpAll(loadAppFonts);

  _approvedTests();
  _sheetTests();
}

void _approvedTests() {
  for (final page in approvedButtons) {
    for (final MapEntry(key: theme, value: tokens) in osmlThemes.entries) {
      if (theme == 'light' && !page.isApprovedInLight) continue;
      testWidgets('the buttons of the ${page.name} page at '
          '${page.screen.width.round()} are typed where the approved ones '
          'are, $theme', (tester) async {
        await captureRenders(
          tester,
          page: 'buttons_${page.name}',
          state: theme,
          widths: [page.screen.width],
          height: page.screen.height,
          builder: (_) => osmlApp(tokens, _ApprovedPlaces(page)),
          beforeCapture: (tester) => tester.pump(),
        );

        expect(tester.takeException(), isNull);
        for (final (index, part) in page.allParts.indexed) {
          _expectAsApproved(tester, find.byKey(ValueKey(index)), part);
        }
      });
    }
  }
}

/// The parts of [page], each where the approved picture has it.
class _ApprovedPlaces extends StatelessWidget {
  const _ApprovedPlaces(this.page);

  final DrawnButtons page;

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: context.osml.color(page.ground),
    child: OsmlLayoutBuilder(
      builder: (_, _) => Stack(
        children: [
          if (page.bar case final bar?)
            Positioned.fill(
              top: bar.top,
              child: ColoredBox(color: context.osml.color(.panel)),
            ),
          for (final (index, part) in page.allParts.indexed)
            Positioned.fromRect(
              key: ValueKey(index),
              rect: part.at,
              child: part.part,
            ),
        ],
      ),
    ),
  );
}

/// How far a letter may stand from its approved place. The approved pages set
/// the same sign in sizes up to one and a half pixels apart.
const _tolerance = 3.0;

void _expectAsApproved(WidgetTester tester, Finder shown, DrawnPart part) {
  final (:at, part: _, :typed, :letters, :rise, :frame) = part;
  expect(tester.getRect(shown), rectMoreOrLessEquals(at, epsilon: 0.1));
  final shownFrame = find.descendant(
    of: shown,
    matching: find.byWidgetPredicate((part) => part is Box || part is Slab),
  );
  expect(shownFrame, frame == null ? findsNothing : findsOneWidget);
  if (frame != null) {
    expect(
      tester.getRect(shownFrame),
      rectMoreOrLessEquals(frame, epsilon: 0.1),
      reason: '$typed, its frame',
    );
  }
  final (typed: shownTyped, :place) = lettersIn(tester, shown);
  expect(shownTyped, typed);
  expect(
    place.center.dy,
    closeTo(at.height / 2 - rise, 1),
    reason: '$typed, its height',
  );
  if (letters == null) {
    expect(place.center.dx, closeTo(at.width / 2, 2), reason: typed);
    return;
  }
  expect(
    at.left + place.left,
    closeTo(letters.left, _tolerance),
    reason: '$typed, its left edge',
  );
  expect(
    place.width,
    closeTo(letters.width, _tolerance),
    reason: '$typed, its width',
  );
}

void _sheetTests() {
  for (final MapEntry(key: name, value: sheet) in _sheets.entries) {
    for (final theme in osmlThemes.keys) {
      testWidgets('${name.replaceAll('_', ' ')}: every state fits the page at '
          'both text sizes, $theme', (tester) async {
        for (final textScale in [1.0, 1.3]) {
          final fingers = await _drawSheet(tester, name, theme, textScale);

          _expectSheet(tester, sheet);
          await _lift(fingers);
        }
      });
    }
  }
}

/// Draws the sheet called [name] and returns the fingers that are still on it.
Future<List<TestGesture>> _drawSheet(
  WidgetTester tester,
  String name,
  String theme,
  double textScale,
) async {
  final sheet = _sheets[name]!;
  final fingers = <TestGesture>[];
  await captureRenders(
    tester,
    page: name,
    state: theme,
    widths: const [390],
    textScales: [textScale],
    builder: (_) => osmlApp(osmlThemes[theme]!, _StateSheet(sheet)),
    beforeCapture: (tester) async {
      await tester.pump();
      fingers.addAll(await _pressRow(tester, sheet));
      // After the fingers, for a touch hides the focus until a key is used.
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
    },
  );
  return fingers;
}

void _expectSheet(WidgetTester tester, _Sheet sheet) {
  expect(tester.takeException(), isNull);
  final focused = FocusManager.instance.primaryFocus!.context!;
  final row = focused.findAncestorWidgetOfExactType<Wrap>()!;
  expect(row.key, const ValueKey(_State.focused));

  const screen = Rect.fromLTWH(0, 0, 390, 844);
  for (final state in sheet.states) {
    final row = tester.getRect(find.byKey(ValueKey(state)));
    expect(screen.expandToInclude(row), screen, reason: state.name);
  }
}

/// Holds a finger on each part of the row of pressed ones.
Future<List<TestGesture>> _pressRow(WidgetTester tester, _Sheet sheet) async {
  final row = find.byKey(const ValueKey(_State.pressed));
  final parts = find.descendant(
    of: row,
    matching: find.byWidgetPredicate(
      (part) => part is Button || part is RoundButton || part is Chip,
    ),
  );
  final fingers = <TestGesture>[
    for (var i = 0; i < sheet.parts.length; i++)
      await tester.startGesture(tester.getCenter(parts.at(i))),
  ];
  await tester.pump(kPressTimeout);
  return fingers;
}

Future<void> _lift(List<TestGesture> fingers) async {
  for (final finger in fingers) {
    await finger.cancel();
  }
}
