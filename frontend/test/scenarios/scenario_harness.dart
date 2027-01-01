import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/scenarios/all_scenarios.dart';
import 'package:frontend/scenarios/log_lines.dart';
import 'package:frontend/scenarios/runner.dart';
import 'package:frontend/scenarios/scenario.dart';

import '../ui/design/page_stage.dart' show compactWindow;

const _shotPrefix = 'SCENARIO_SHOT ';

/// Runs the scripted run [name] to its end in a window of [window], and returns
/// what [look] sees at each of its shots. A run that fails fails the test.
Future<List<T>> shotsOfRun<T>(
  WidgetTester tester,
  String name,
  T Function() look, {
  Size window = compactWindow,
  List<Scenario>? scenarios,
}) async {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = window;
  addTearDown(tester.view.reset);
  final shots = <T>[];
  final probe = ScenarioProbe(tester);
  probe.onLine = (line) {
    if (line.startsWith(_shotPrefix)) shots.add(look());
  };
  probe.run([name], scenarios ?? allScenarios());
  await probe.pumpToEnd();
  expect(probe.lines, [...probe.shots, scenarioDoneLine]);
  return shots;
}

/// Runs scenarios under the test's fake clock and keeps what they `print`.
class ScenarioProbe {
  ScenarioProbe(this.tester);

  final WidgetTester tester;
  final lines = <String>[];
  int starts = 0;

  /// What a run waits for once a frame is laid out. A widget test paints
  /// nothing, so the engine never reports a frame here.
  Future<void> Function(int frame) painted = (_) async {};
  bool finished = false;

  /// Called for each printed line, with the screen as it was when the line was
  /// printed. It may use the [tester], as the pump that printed the line is
  /// over by then.
  void Function(String line)? onLine;

  /// The lines that [onLine] has not had yet, each with the last frame that was
  /// drawn before it.
  final _untold = <({String line, Duration frame})>[];

  Duration get _lastFrame => tester.binding.currentSystemFrameTimeStamp;

  List<String> get shots => _starting(_shotPrefix);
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
          if (onLine != null) _untold.add((line: line, frame: _lastFrame));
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
          start: attach,
          painted: painted,
        ).whenComplete(() => finished = true),
      );
    });
  }

  /// Shows [app]. `runApp` itself refuses to run inside the capturing zone.
  void attach(Widget app) {
    starts++;
    final binding = tester.binding;
    binding.attachRootWidget(binding.wrapWithDefaultView(app));
    binding.scheduleFrame();
  }

  /// Advances the fake clock a millisecond at a time until [done].
  Future<void> pumpUntil(bool Function() done, {int maxMs = 20000}) async {
    await tester.pump();
    _tellLines();
    for (var ms = 0; ms < maxMs && !done(); ms++) {
      await tester.pump(const Duration(milliseconds: 1));
      _tellLines();
    }
    expect(done(), isTrue, reason: 'not reached; printed: $lines');
  }

  void _tellLines() {
    for (final (:line, :frame) in _untold) {
      expect(_lastFrame, frame, reason: 'a frame was drawn after "$line"');
      onLine!(line);
    }
    _untold.clear();
  }

  Future<void> pumpToEnd() => pumpUntil(() => finished);
}
