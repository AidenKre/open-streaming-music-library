import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/scenario_main.dart' as scenario_main;
import 'package:frontend/scenarios/log_lines.dart';
import 'package:frontend/scenarios/scenario.dart';

import 'scenario_harness.dart';

Scenario _scenario(
  List<ScenarioStep> steps, {
  Widget home = const SizedBox(),
  void Function()? onOpen,
}) => Scenario(
  name: 'sample',
  open: () {
    onOpen?.call();
    return ScenarioScreen(home: home, steps: steps);
  },
);

const _opened = ScenarioStep(label: 'Opened', action: 'open');

Map<String, Object?> _shot(String line) =>
    jsonDecode(line.substring('SCENARIO_SHOT '.length)) as Map<String, Object?>;

void main() {
  _orderTests();
  _timingTests();
  _stepFailureTests();
  _screenFailureTests();
  _refusalTests();
}

void _orderTests() {
  testWidgets('each step prints one shot line in order, then done', (
    tester,
  ) async {
    final handler = FlutterError.onError;
    final word = ValueNotifier('first');
    String? drawn;
    final drawnAtLine = <String?>[];
    final probe = ScenarioProbe(tester)..onLine = (_) => drawnAtLine.add(drawn);
    probe.run(
      ['sample'],
      [
        _scenario(
          [
            _opened,
            ScenarioStep(
              label: 'Changed',
              action: 'change',
              run: () async => word.value = 'second',
            ),
            ScenarioStep(
              label: 'Again',
              action: 'change again',
              run: () async => word.value = 'third',
            ),
          ],
          home: ValueListenableBuilder(
            valueListenable: word,
            builder: (_, value, _) => Text(drawn = value),
          ),
        ),
      ],
    );
    await probe.pumpToEnd();
    expect(probe.starts, 1);
    expect(probe.lines, hasLength(4));
    expect(probe.lines.take(3).map(_shot), [
      {'label': 'Opened', 'action': 'open'},
      {'label': 'Changed', 'action': 'change'},
      {'label': 'Again', 'action': 'change again'},
    ]);
    expect(probe.lines.last, scenarioDoneLine);
    // The screen already showed each step's result when its line was printed.
    expect(drawnAtLine.take(3), ['first', 'second', 'third']);
    expect(FlutterError.onError, same(handler));
  });
}

void _timingTests() {
  testWidgets('the screen is held 2 s after each line', (tester) async {
    var ran = false;
    final probe = ScenarioProbe(tester);
    probe.run(
      ['sample'],
      [
        _scenario([
          _opened,
          ScenarioStep(
            label: 'Next',
            action: 'next',
            run: () async => ran = true,
          ),
        ]),
      ],
    );
    await probe.pumpUntil(() => probe.shots.length == 1);
    await tester.pump(const Duration(milliseconds: 1998));
    expect(ran, isFalse);
    expect(probe.lines, hasLength(1));
    await probe.pumpUntil(() => probe.shots.length == 2);
    expect(ran, isTrue);
    await tester.pump(const Duration(milliseconds: 1998));
    expect(probe.dones, isEmpty);
    await probe.pumpToEnd();
    expect(probe.dones, hasLength(1));
  });

  testWidgets('a line waits for its own action to finish', (tester) async {
    final probe = ScenarioProbe(tester);
    probe.run(
      ['sample'],
      [
        _scenario([
          ScenarioStep(
            label: 'Slow',
            action: 'load',
            run: () => Future<void>.delayed(const Duration(seconds: 3)),
          ),
        ]),
      ],
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 2999));
    expect(probe.lines, isEmpty);
    await probe.pumpToEnd();
    expect(probe.shots, hasLength(1));
  });
}

void _stepFailureTests() {
  testWidgets('a step that throws ends the run with one failed line', (
    tester,
  ) async {
    var later = false;
    final probe = ScenarioProbe(tester);
    probe.run(
      ['sample'],
      [
        _scenario([
          _opened,
          ScenarioStep(
            label: 'Broken',
            action: 'press play',
            run: () async => throw StateError('boom\nsecond line'),
          ),
          ScenarioStep(
            label: 'Later',
            action: 'later',
            run: () async => later = true,
          ),
        ]),
      ],
    );
    await probe.pumpToEnd();
    expect(later, isFalse);
    expect(probe.lines, hasLength(2));
    expect(probe.failures.single, probe.lines.last);
    expect(
      probe.failures.single,
      allOf(contains('press play'), contains('boom')),
    );
    expect(probe.failures.single, isNot(contains('\n')));
  });
}

void _screenFailureTests() {
  testWidgets('a page that cannot be built fails without a shot', (
    tester,
  ) async {
    final handler = FlutterError.onError;
    final probe = ScenarioProbe(tester);
    probe.run(
      ['sample'],
      [
        _scenario([
          _opened,
        ], home: Builder(builder: (_) => throw StateError('no page'))),
      ],
    );
    await probe.pumpToEnd();
    tester.takeException();
    expect(probe.lines.single, startsWith('SCENARIO_FAILED '));
    expect(probe.lines.single, contains('no page'));
    expect(FlutterError.onError, same(handler));
  });

  testWidgets('an error reported during a hold fails the run', (tester) async {
    final probe = ScenarioProbe(tester);
    probe.run(
      ['sample'],
      [
        _scenario([_opened]),
      ],
    );
    await probe.pumpUntil(() => probe.shots.length == 1);
    FlutterError.reportError(FlutterErrorDetails(exception: 'late trouble'));
    FlutterError.reportError(FlutterErrorDetails(exception: 'more trouble'));
    await probe.pumpToEnd();
    tester.takeException();
    expect(probe.dones, isEmpty);
    expect(probe.failures.single, contains('late trouble'));
    expect(probe.lines.last, probe.failures.single);
  });
}

void _refusalTests() {
  testWidgets('a run that cannot start writes one failed line', (tester) async {
    var opened = 0;
    final good = _scenario([_opened], onOpen: () => opened++);
    final cases = <String, (List<String>, List<Scenario>, bool)>{
      'missing': (['missing'], [good], true),
      'scenario': (<String>[], [good], true),
      'debug': (['sample'], [good], false),
    };
    for (final MapEntry(key: word, value: (args, all, debug))
        in cases.entries) {
      final probe = ScenarioProbe(tester)..run(args, all, debug: debug);
      await probe.pumpToEnd();
      expect(probe.lines.single, startsWith('SCENARIO_FAILED '), reason: word);
      expect(probe.lines.single, contains(word));
      expect(probe.starts, 0, reason: word);
    }
    expect(opened, 0);
  });

  testWidgets('a scenario without steps is a failure', (tester) async {
    final probe = ScenarioProbe(tester)..run(['sample'], [_scenario([])]);
    await probe.pumpToEnd();
    expect(probe.lines.single, startsWith('SCENARIO_FAILED '));
  });

  testWidgets('the entry point takes the name from its arguments', (
    tester,
  ) async {
    final probe = ScenarioProbe(tester);
    var finished = false;
    probe.capture(() {
      scenario_main
          .main(['no_such_scenario'])
          .whenComplete(() => finished = true)
          .ignore();
    });
    await probe.pumpUntil(() => finished);
    expect(
      probe.lines.single,
      allOf(
        startsWith('SCENARIO_FAILED '),
        contains('no_such_scenario'),
        contains('integrations_connect'),
      ),
    );
  });
}
