import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/scenario_main.dart' as scenario_main;
import 'package:frontend/scenarios/log_lines.dart';
import 'package:frontend/scenarios/scenario.dart';

import 'scenario_harness.dart';

Scenario _scenario(Widget home, List<ScenarioStep> steps) => Scenario(
  name: 'sample',
  open: () => ScenarioScreen(home: home, steps: steps),
);

void _launchRoute(WidgetTester tester, String route) {
  final dispatcher = tester.binding.platformDispatcher;
  dispatcher.defaultRouteNameTestValue = route;
  addTearDown(dispatcher.clearDefaultRouteNameTestValue);
}

/// What the entry point prints when the phone passes [route] and no arguments.
Future<String> _runMain(WidgetTester tester, String route) async {
  _launchRoute(tester, route);
  final probe = ScenarioProbe(tester);
  var finished = false;
  probe.capture(() {
    scenario_main.main([]).whenComplete(() => finished = true).ignore();
  });
  await probe.pumpUntil(() => finished);
  return probe.lines.single;
}

void main() {
  _settleTests();
  _routeTests();
}

void _settleTests() {
  testWidgets('a line waits for the transition its step started', (
    tester,
  ) async {
    late BuildContext context;
    final route = MaterialPageRoute<void>(builder: (_) => const Text('next'));
    final atLine = <AnimationStatus?>[];
    final probe = ScenarioProbe(tester)
      ..onLine = (_) => atLine.add(route.animation?.status);
    probe.run(
      ['sample'],
      [
        _scenario(
          Builder(
            builder: (c) {
              context = c;
              return const Text('first');
            },
          ),
          [
            ScenarioStep(
              label: 'Pushed',
              action: 'push',
              run: () async => Navigator.of(context).push(route).ignore(),
            ),
          ],
        ),
      ],
    );
    await probe.pumpToEnd();
    expect(atLine.first, AnimationStatus.completed);
    expect(probe.lines.last, scenarioDoneLine);
  });

  testWidgets('a line waits until its frame is painted', (tester) async {
    final waits = <Completer<void>>[];
    final probe = ScenarioProbe(tester)
      ..painted = (_) {
        waits.add(Completer());
        return waits.last.future;
      };
    probe.run(
      ['sample'],
      [
        _scenario(const Text('home'), const [
          ScenarioStep(label: 'Opened', action: 'open'),
        ]),
      ],
    );
    // The first frame, before any step.
    await probe.pumpUntil(() => waits.length == 1);
    waits.single.complete();
    await probe.pumpUntil(() => waits.length == 2);
    await tester.pump(const Duration(seconds: 1));
    expect(probe.lines, isEmpty);

    waits.last.complete();
    await tester.pump();
    expect(probe.shots, hasLength(1));
    await probe.pumpToEnd();
  });

  testWidgets('a screen that never settles is captured after the cap', (
    tester,
  ) async {
    final probe = ScenarioProbe(tester);
    probe.run(
      ['sample'],
      [
        _scenario(const CircularProgressIndicator(), const [
          ScenarioStep(label: 'Busy', action: 'open'),
        ]),
      ],
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(probe.lines, isEmpty);
    await probe.pumpToEnd();
    expect(probe.shots, hasLength(1));
    expect(probe.lines.last, scenarioDoneLine);
  });
}

void _routeTests() {
  testWidgets('without arguments the name is the launch route', (tester) async {
    expect(
      await _runMain(tester, 'no_such_scenario'),
      allOf(startsWith('SCENARIO_FAILED '), contains('no_such_scenario')),
    );
    expect(await _runMain(tester, '/'), contains('got []'));
  });

  testWidgets('a launch route that names no page still opens the home', (
    tester,
  ) async {
    _launchRoute(tester, 'sample');
    final probe = ScenarioProbe(tester);
    probe.run(
      ['sample'],
      [
        _scenario(const Text('home'), const [
          ScenarioStep(label: 'Opened', action: 'open'),
        ]),
      ],
    );
    await probe.pumpUntil(() => probe.shots.length == 1);
    expect(find.text('home'), findsOneWidget);
    await probe.pumpToEnd();
    expect(probe.failures, isEmpty);
  });
}
