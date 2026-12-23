import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/scenarios/runner.dart';
import 'package:frontend/scenarios/scenario.dart';

/// Runs scenarios under the test's fake clock and keeps what they `print`.
class ScenarioProbe {
  ScenarioProbe(this.tester);

  final WidgetTester tester;
  final lines = <String>[];
  int starts = 0;
  bool finished = false;

  /// Called for each printed line, at the moment it is printed.
  void Function(String line)? onLine;

  List<String> get shots => _starting('SCENARIO_SHOT ');
  List<String> get failures => _starting('SCENARIO_FAILED ');
  List<String> get dones => _starting('SCENARIO_DONE');

  List<String> _starting(String prefix) => [
    for (final line in lines)
      if (line.startsWith(prefix)) line,
  ];

  /// Runs [body] with its `print` output kept in [lines].
  void capture(void Function() body) {
    runZoned(
      body,
      zoneSpecification: ZoneSpecification(
        print: (_, _, _, line) {
          lines.add(line);
          onLine?.call(line);
        },
      ),
    );
  }

  void run(List<String> args, List<Scenario> scenarios, {bool debug = true}) {
    capture(() {
      unawaited(
        runScenario(
          args,
          scenarios: scenarios,
          debug: debug,
          start: _attach,
        ).whenComplete(() => finished = true),
      );
    });
  }

  // `runApp` itself refuses to run inside the capturing zone.
  void _attach(Widget app) {
    starts++;
    final binding = tester.binding;
    binding.attachRootWidget(binding.wrapWithDefaultView(app));
    binding.scheduleFrame();
  }

  /// Advances the fake clock a millisecond at a time until [done].
  Future<void> pumpUntil(bool Function() done, {int maxMs = 10000}) async {
    await tester.pump();
    for (var ms = 0; ms < maxMs && !done(); ms++) {
      await tester.pump(const Duration(milliseconds: 1));
    }
    expect(done(), isTrue, reason: 'not reached; printed: $lines');
  }

  Future<void> pumpToEnd() => pumpUntil(() => finished);
}
