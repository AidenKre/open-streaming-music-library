import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/round_button.dart';
import 'package:frontend/ui/design/switch.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/osml_app.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/render_capture.dart';
import '../../helpers/tints.dart';

void main() {
  setUpAll(loadAppFonts);

  _renderTests();
}

const _heldSwitch = ValueKey('held switch');
const _heldButton = ValueKey('held button');

/// The switch in its four states, one more to hold, and a round button to
/// hold in the room the player bar gives it.
Widget _sheet(OsmlTokens tokens) => osmlApp(
  tokens,
  Padding(
    padding: const EdgeInsets.all(16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final (isOn, enabled) in const [
          (true, true),
          (false, true),
          (true, false),
          (false, false),
        ])
          Switch(
            label: 'Switch',
            isOn: isOn,
            enabled: enabled,
            onChanged: (_) {},
          ),
        Switch(key: _heldSwitch, label: 'Held', isOn: true, onChanged: (_) {}),
        SizedBox(
          key: _heldButton,
          width: 46,
          height: 44,
          child: RoundButton(sign: .pause, label: 'Pause', onTap: () {}),
        ),
      ],
    ),
  ),
);

Future<void> _hold(WidgetTester tester) async {
  for (final (pointer, key) in [(1, _heldSwitch), (2, _heldButton)]) {
    final finger = await tester.createGesture(pointer: pointer);
    await finger.down(tester.getCenter(find.byKey(key)));
    addTearDown(finger.cancel);
  }
  await tester.pump(kPressTimeout);
  expect(tintsIn(tester, find.byKey(_heldSwitch)), hasLength(1));
}

void _renderTests() {
  for (final MapEntry(key: theme, value: tokens) in osmlThemes.entries) {
    testWidgets('switches and held parts, in the $theme theme', (tester) async {
      await captureRenders(
        tester,
        page: 'switches_$theme',
        state: 'held',
        widths: const [390],
        height: 360,
        builder: (_) => _sheet(tokens),
        beforeCapture: _hold,
      );
    });
  }
}
