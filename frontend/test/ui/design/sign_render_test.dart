import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/switch.dart';
import 'package:frontend/ui/design/tick_box.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/osml_app.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/render_capture.dart';
import '../../helpers/typed_parts.dart';
import 'approved_signs.dart';

/// [child] with its middle at [middle] of a [Stack].
Widget _centredAt(Offset middle, Widget child) => Positioned(
  left: middle.dx,
  top: middle.dy,
  child: FractionalTranslation(
    translation: const Offset(-0.5, -0.5),
    child: child,
  ),
);

Widget _signOf(DrawnSign drawn, OsmlTokens osml) {
  final sign = Sign(
    key: ValueKey(drawn),
    drawn.sign,
    label: drawn.label,
    size: drawn.size,
    weight: drawn.weight,
    ink: drawn.ink,
    isPrintedTwice: drawn.isPrintedTwice,
  );
  final target = drawn.target;
  if (target == null) return _centredAt(drawn.letters.middle, sign);
  return Positioned.fromRect(
    rect: target,
    child: Semantics(
      container: true,
      button: true,
      child: ColoredBox(
        color: osml.color(drawn.isOnSlab ? .text : .background),
        child: Stack(
          children: [_centredAt(drawn.letters.middle - target.topLeft, sign)],
        ),
      ),
    ),
  );
}

/// The parts of [page], each where the approved picture has it.
class _ApprovedPlaces extends StatelessWidget {
  const _ApprovedPlaces(this.page);

  final DrawnPage page;

  @override
  Widget build(BuildContext context) {
    final osml = context.osml;
    final word = osml.type(.body).copyWith(color: osml.color(.text));

    return Stack(
      children: [
        for (final sign in page.signs) _signOf(sign, osml),
        for (final MapEntry(key: place, value: text) in page.words.entries)
          Positioned.fromRect(
            rect: place,
            child: FittedBox(child: Text(text, style: word)),
          ),
        for (final MapEntry(key: place, value: box) in page.tickBoxes.entries)
          _centredAt(
            place.center,
            Opacity(
              // As the row fades that cannot be picked.
              opacity: box.look == .unpickable ? 0.5 : 1,
              child: TickBox(
                key: ValueKey(place),
                look: box.look,
                label: box.label,
                onTap: () {},
              ),
            ),
          ),
        for (final MapEntry(key: place, value: drawn) in page.switches.entries)
          Positioned(
            left: place.left,
            top: place.center.dy,
            child: FractionalTranslation(
              translation: const Offset(0, -0.5),
              child: Switch(
                key: ValueKey(place),
                label: drawn.label,
                isOn: drawn.isOn,
                onChanged: (_) {},
              ),
            ),
          ),
      ],
    );
  }
}

/// Every sign beside its name, then one in each size and printed twice.
class _SignSheet extends StatelessWidget {
  const _SignSheet();

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: .start,
    children: [
      Expanded(
        child: Wrap(
          direction: .vertical,
          children: [
            for (final sign in OsmlSign.values)
              _Named(sign.name, Sign(sign, label: sign.name)),
          ],
        ),
      ),
      Wrap(
        spacing: 12,
        crossAxisAlignment: .center,
        children: [
          for (final size in SignSize.values)
            for (final sign in [OsmlSign.play, OsmlSign.speaker])
              Sign(sign, label: '${sign.name} ${size.name}', size: size),
          for (final sign in [OsmlSign.play, OsmlSign.speaker])
            Sign(
              sign,
              label: '${sign.name} twice',
              size: .large,
              isPrintedTwice: true,
            ),
        ],
      ),
    ],
  );
}

/// The room the sheet has for a sign beside its name.
const _signRoom = 66.0;

/// A part with [name] at its right.
class _Named extends StatelessWidget {
  const _Named(this.name, this.part);

  final String name;
  final Widget part;

  @override
  Widget build(BuildContext context) {
    final osml = context.osml;
    return SizedBox(
      width: 195,
      height: 32,
      child: Row(
        children: [
          SizedBox(
            width: _signRoom,
            child: Center(child: part),
          ),
          Text(
            name,
            style: osml.type(.label).copyWith(color: osml.color(.textMuted)),
          ),
        ],
      ),
    );
  }
}

/// The tick box in its looks, and a switch in its states. The first of each
/// is the one the keyboard can be brought to.
class _ControlSheet extends StatelessWidget {
  const _ControlSheet();

  static const _reason = 'The server decides this. Ask the person who runs it.';

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: .start,
    spacing: 12,
    children: [
      for (final (name, isOn, enabled, reason) in [
        ('focused', true, true, null),
        ('on', true, true, null),
        ('off', false, true, null),
        ('disabled, on', true, false, null),
        ('disabled, off', false, false, null),
        ('locked, on', true, true, _reason),
        ('locked, off', false, true, _reason),
      ])
        Switch(
          key: ValueKey(name),
          label: name,
          isOn: isOn,
          onChanged: (_) {},
          enabled: enabled,
          lockedBecause: reason,
        ),
      Row(
        children: [
          for (final look in TickBoxLook.values)
            TickBox(look: look, label: look.name, onTap: () {}),
        ],
      ),
    ],
  );
}

void main() {
  setUpAll(loadAppFonts);

  _approvedPageTests();
  _sheetTests();
}

void _approvedPageTests() {
  for (final page in approvedPages) {
    for (final MapEntry(key: theme, value: tokens) in osmlThemes.entries) {
      if (theme == 'light' && !page.isApprovedInLight) continue;
      testWidgets('the parts of the ${page.name} page at ${page.screen.width} '
          'are as wide as the approved ones in the $theme theme', (
        tester,
      ) async {
        await captureRenders(
          tester,
          page: 'signs_${page.name}',
          state: theme,
          widths: [page.screen.width],
          height: page.screen.height,
          builder: (context) => osmlApp(tokens, _ApprovedPlaces(page)),
          beforeCapture: (tester) => tester.pump(),
        );

        expect(tester.takeException(), isNull);
        _expectApprovedSizes(tester, page);
      });
    }
  }
}

/// The width of every character of the typeface, as a part of its size.
const _letterWidth = 0.632;

/// The approved pages set signs in more sizes than the app has, up to one pixel
/// from the app's, which is 0.632 a letter. Two sizes of the app are always
/// further apart than this.
const _letterTolerance = 0.64;

/// The same for the width of a whole sign, of up to five letters.
const _signTolerance = 3.0;

void _expectApprovedSizes(WidgetTester tester, DrawnPage page) {
  for (final drawn in page.signs) {
    final size = drawn.letters.size;
    if (size == null) continue;
    final sign = find.byKey(ValueKey(drawn));
    final width = tester.getSize(sign).width;
    final spacing = textStylesIn(tester, sign).first.letterSpacing!;
    expect(
      width / drawn.sign.characters.length - spacing,
      closeTo(size * _letterWidth, _letterTolerance),
      reason: drawn.label,
    );
    expect(
      width,
      closeTo(drawn.letters.width ?? width, _signTolerance),
      reason: drawn.label,
    );
  }
  for (final MapEntry(key: place, value: box) in page.tickBoxes.entries) {
    final drawing = find.descendant(
      of: find.byKey(ValueKey(place)),
      matching: find.byType(Sign),
    );
    expect(
      tester.getRect(drawing),
      rectMoreOrLessEquals(place, epsilon: 1.5),
      reason: box.label,
    );
  }
  for (final MapEntry(key: place, value: drawn) in page.switches.entries) {
    Rect sideOf(String side) => tester.getRect(
      find.descendant(
        of: find.byKey(ValueKey(place)),
        matching: find.text(side),
      ),
    );
    expect(
      sideOf('[').expandToInclude(sideOf(']')),
      rectMoreOrLessEquals(place, epsilon: 1.5),
      reason: drawn.label,
    );
  }
}

void _sheetTests() {
  for (final MapEntry(key: theme, value: tokens) in osmlThemes.entries) {
    testWidgets('every sign fits its place at both text sizes in the $theme '
        'theme', (tester) async {
      await captureRenders(
        tester,
        page: 'signs_all',
        state: theme,
        widths: const [390],
        textScales: const [1, 1.3],
        builder: (context) => osmlApp(tokens, const _SignSheet()),
        beforeCapture: (tester) async {
          await tester.pump();
          expect(tester.takeException(), isNull);
          for (final sign in OsmlSign.values) {
            final drawn = find.byWidgetPredicate(
              (part) => part is Sign && part.label == sign.name,
            );
            expect(tester.getSize(drawn).width, lessThan(_signRoom));
          }
        },
      );
    });

    testWidgets('a switch in each state and a tick box in each look are drawn '
        'at both text sizes in the $theme theme', (tester) async {
      await captureRenders(
        tester,
        page: 'switches',
        state: theme,
        widths: const [390],
        textScales: const [1, 1.3],
        builder: (context) => osmlApp(tokens, const _ControlSheet()),
        beforeCapture: (tester) async {
          await tester.pump();
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();

          expect(tester.takeException(), isNull);
          final focused = FocusManager.instance.primaryFocus!.context!;
          expect(
            focused.findAncestorWidgetOfExactType<Switch>()!.label,
            'focused',
          );
        },
      );
    });
  }
}
