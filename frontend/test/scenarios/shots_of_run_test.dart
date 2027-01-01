import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/scenarios/scenario.dart';

import 'scenario_harness.dart';

/// A run that shows "first" and then writes what each of [words] says. A null
/// word is a step that fails.
List<Scenario> _runOf(List<String?> words) => [
  Scenario(
    name: 'words',
    open: () {
      final word = ValueNotifier('first');
      return ScenarioScreen(
        home: ValueListenableBuilder(
          valueListenable: word,
          builder: (_, value, _) =>
              Text(value, textDirection: TextDirection.ltr),
        ),
        steps: [
          const ScenarioStep(label: 'Opened', action: 'open'),
          for (final next in words)
            ScenarioStep(
              label: 'Written',
              action: 'write',
              run: () async => word.value = next!,
            ),
        ],
      );
    },
  ),
];

String _written(WidgetTester tester) =>
    tester.widget<Text>(find.byType(Text)).data!;

void main() {
  _shotTests();
  _failureTests();
}

void _shotTests() {
  testWidgets('a run is looked at as the screen was at each of its shots, in '
      'the window that is asked for', (tester) async {
    final shots = await shotsOfRun(
      tester,
      'words',
      () => (_written(tester), tester.view.physicalSize),
      window: const Size(500, 700),
      scenarios: _runOf(['second', 'third']),
    );

    expect(shots, const [
      ('first', Size(500, 700)),
      ('second', Size(500, 700)),
      ('third', Size(500, 700)),
    ]);
  });
}

void _failureTests() {
  testWidgets('a run that fails fails the test', (tester) async {
    Object? thrown;
    try {
      await shotsOfRun(
        tester,
        'words',
        () => _written(tester),
        scenarios: _runOf([null]),
      );
    } on TestFailure catch (failure) {
      thrown = failure;
    }

    expect('$thrown', contains('SCENARIO_FAILED'));
  });
}
