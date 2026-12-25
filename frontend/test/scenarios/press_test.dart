import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/scenarios/log_lines.dart';
import 'package:frontend/scenarios/press.dart';
import 'package:frontend/scenarios/scenario.dart';
import 'package:frontend/ui/design/button.dart' as design;
import 'package:frontend/ui/design/round_button.dart';

import 'scenario_harness.dart';

/// Buttons, and what was pressed of them, in order.
class _Buttons {
  final pressed = <String>[];

  VoidCallback _press(String name) =>
      () => pressed.add(name);

  Widget ofDesign(
    String name, {
    Key? key,
    bool enabled = true,
    bool isBusy = false,
  }) => design.Button(
    key: key,
    label: name,
    enabled: enabled,
    isBusy: isBusy,
    onTap: _press(name),
  );

  Widget round(String name) =>
      RoundButton(sign: .next, label: name, onTap: _press(name));

  Widget material(String name, {Key? key, bool enabled = true}) => TextButton(
    key: key,
    onPressed: enabled ? _press(name) : null,
    child: Text(name),
  );
}

/// A scenario that shows [buttons] and presses at each of [keys], in order.
Scenario _pressing(List<String> keys, {required List<Widget> buttons}) =>
    Scenario(
      name: 'sample',
      open: () => ScenarioScreen(
        home: Column(children: buttons),
        steps: [
          for (final key in keys)
            ScenarioStep(
              label: 'Pressed',
              action: 'press',
              run: () async => pressButton(ValueKey(key)),
            ),
        ],
      ),
    );

Widget _keyed(String key, List<Widget> children) =>
    Row(key: ValueKey(key), children: children);

void main() {
  testWidgets('a step presses the first button at or inside its key, one of '
      'the design as well as one of Material', (tester) async {
    final buttons = _Buttons();
    final probe = ScenarioProbe(tester)
      ..run(
        ['sample'],
        [
          _pressing(
            ['design', 'round', 'material', 'material first', 'design first'],
            buttons: [
              buttons.ofDesign('Play', key: const ValueKey('design')),
              _keyed('round', [buttons.round('Next')]),
              buttons.material('Connect', key: const ValueKey('material')),
              _keyed('material first', [
                buttons.material('Finish'),
                buttons.ofDesign('Shuffle'),
              ]),
              _keyed('design first', [
                buttons.ofDesign('Retry'),
                buttons.material('Enable'),
              ]),
            ],
          ),
        ],
      );
    await probe.pumpToEnd();

    expect(probe.lines.last, scenarioDoneLine);
    expect(buttons.pressed, ['Play', 'Next', 'Connect', 'Finish', 'Retry']);
  });

  testWidgets('a press on a disabled button fails the run and names the key, '
      'also where an enabled one follows', (tester) async {
    final buttons = _Buttons();
    final probe = ScenarioProbe(tester)
      ..run(
        ['sample'],
        [
          _pressing(
            ['off, then on'],
            buttons: [
              _keyed('off, then on', [
                buttons.ofDesign('Play', enabled: false),
                buttons.material('Connect'),
              ]),
              buttons.ofDesign(
                'Next',
                key: const ValueKey('off'),
                enabled: false,
              ),
              buttons.ofDesign(
                'Retry',
                key: const ValueKey('busy'),
                isBusy: true,
              ),
              buttons.material(
                'Enable',
                key: const ValueKey('material off'),
                enabled: false,
              ),
            ],
          ),
        ],
      );
    await probe.pumpToEnd();

    expect(probe.lines.single, startsWith('SCENARIO_FAILED '));
    expect(probe.lines.single, contains('off, then on'));
    for (final key in ['off', 'busy', 'material off', 'nowhere']) {
      expect(
        () => pressButton(ValueKey(key)),
        throwsA(
          isA<StateError>().having((e) => e.message, 'message', contains(key)),
        ),
      );
    }
    expect(buttons.pressed, isEmpty);
  });
}
