import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/pressable.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/state_renders.dart';

const _label = 'Play next';

/// What a state is called and is made of, and what brings the first of the two
/// on the page into it.
typedef _State = ({String name, Set<WidgetState> states, EnterState enter});

final _states = <_State>[
  (name: 'resting', states: {}, enter: enterWithoutInput),
  (
    name: 'hovered',
    states: {WidgetState.hovered},
    enter: (tester) async {
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: tester.getCenter(find.text(_label)));
      return mouse.removePointer;
    },
  ),
  (name: 'focused', states: {WidgetState.focused}, enter: enterByTab),
  (
    name: 'pressed',
    states: {WidgetState.pressed},
    enter: (tester) async {
      final finger = await tester.startGesture(
        tester.getCenter(find.text(_label)),
      );
      await tester.pump(kPressTimeout);
      return finger.cancel;
    },
  ),
  (name: 'disabled', states: {WidgetState.disabled}, enter: enterWithoutInput),
];

/// A framed word, drawn differently in each state but the focused one, which
/// has the ring of the [Pressable] only.
class _Word extends StatelessWidget {
  const _Word(this.word, this.states);

  final String word;
  final Set<WidgetState> states;

  @override
  Widget build(BuildContext context) {
    final osml = context.osml;
    final OsmlColor ground;
    final OsmlColor ink;
    if (states.contains(WidgetState.pressed)) {
      (ground, ink) = (.tap, .textInverse);
    } else if (states.contains(WidgetState.hovered)) {
      (ground, ink) = (.selection, .text);
    } else {
      final disabled = states.contains(WidgetState.disabled);
      (ground, ink) = (.background, disabled ? .textMuted : .text);
    }

    return DecoratedBox(
      decoration: BoxDecoration(
        color: osml.color(ground),
        border: Border.all(
          color: osml.color(ink == .textMuted ? .border : .borderStrong),
        ),
      ),
      child: Padding(
        padding: EdgeInsets.all(osml.space(.sm)),
        child: Text(
          word,
          style: osml.type(.body).copyWith(color: osml.color(ink)),
        ),
      ),
    );
  }
}

/// A page with two neighbours, a word and a smaller 'x', in [tokens].
Widget _page({
  required OsmlTokens tokens,
  required bool enabled,
  required ValueChanged<Set<WidgetState>> onDrawn,
}) => appOnGround(
  tokens,
  OsmlTextScaleCap(
    child: Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Pressable(
          enabled: enabled,
          onTap: () {},
          builder: (_, states) {
            onDrawn({...states});
            return _Word(_label, states);
          },
        ),
        Pressable(onTap: () {}, builder: (_, states) => _Word('x', states)),
      ],
    ),
  ),
);

void main() {
  setUpAll(loadAppFonts);

  _stateTests();
}

void _stateTests() {
  for (final theme in osmlThemes.keys) {
    for (final state in _states) {
      testWidgets('a ${state.name} one is drawn as such in the $theme theme at '
          'both text sizes', (tester) async {
        Set<WidgetState>? drawn;
        await captureState(
          tester,
          page: 'pressable_$theme',
          state: state.name,
          enter: state.enter,
          builder: (context) => _page(
            tokens: osmlThemes[theme]!,
            enabled: !state.states.contains(WidgetState.disabled),
            onDrawn: (states) => drawn = states,
          ),
          expectInState: (textScale) {
            expect(drawn, state.states, reason: 'at $textScale');
            expect(tester.takeException(), isNull);
          },
        );
      });
    }
  }
}
