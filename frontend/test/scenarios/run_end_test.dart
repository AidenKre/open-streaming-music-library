import 'dart:async';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/scenarios/runner.dart';
import 'package:frontend/scenarios/scenario.dart';

import '../helpers/app_lifecycle.dart';
import 'scenario_harness.dart';

const _opened = ScenarioStep(label: 'Opened', action: 'open');

List<Scenario> _sampleOf(List<ScenarioStep> steps) => [
  Scenario(
    name: 'sample',
    open: () => ScenarioScreen(home: const SizedBox(), steps: steps),
  ),
];

ScenarioProbe _run(
  WidgetTester tester,
  List<ScenarioStep> steps, {
  Future<void> Function(int frame)? painted,
}) {
  final probe = ScenarioProbe(tester);
  if (painted != null) probe.painted = painted;
  return probe..run(['sample'], _sampleOf(steps));
}

/// Hands the app an error that no code caught, as the engine does. In a widget
/// test such an error goes to the zone of the test instead.
void _reportUncaught(String error) =>
    PlatformDispatcher.instance.onError?.call(StateError(error), .empty);

void main() {
  _uncaughtErrorTests();
  _noFrameTests();
  _paintingTests();
  _realPaintingTests();
  _endlessStepTests();
}

void _uncaughtErrorTests() {
  late List<String> toldEarlier;
  bool earlier(Object error, StackTrace _) {
    toldEarlier.add('$error');
    return true;
  }

  setUp(() {
    toldEarlier = [];
    final before = PlatformDispatcher.instance.onError;
    PlatformDispatcher.instance.onError = earlier;
    addTearDown(() => PlatformDispatcher.instance.onError = before);
  });

  testWidgets('an uncaught error during a hold fails the run and also reaches '
      'the earlier handler, which is back afterwards', (tester) async {
    final probe = _run(tester, [_opened]);
    await probe.pumpUntil(() => probe.shots.length == 1);
    _reportUncaught('first trouble');
    _reportUncaught('second trouble');
    await probe.pumpToEnd();

    expect(probe.lines, hasLength(2));
    expect(probe.lines.last, startsWith('SCENARIO_FAILED '));
    expect(probe.lines.last, contains('first trouble'));
    expect(toldEarlier, [
      'Bad state: first trouble',
      'Bad state: second trouble',
    ]);
    expect(PlatformDispatcher.instance.onError, same(earlier));
  });

  testWidgets('an uncaught error ends a run whose step still waits, and the '
      'steps after it never run', (tester) async {
    final answer = Completer<void>();
    var isWaiting = false;
    var ranLater = false;
    final probe = _run(tester, [
      ScenarioStep(
        label: 'Loaded',
        action: 'load',
        run: () {
          isWaiting = true;
          return answer.future;
        },
      ),
      ScenarioStep(
        label: 'Later',
        action: 'later',
        run: () async => ranLater = true,
      ),
    ]);
    await probe.pumpUntil(() => isWaiting);
    _reportUncaught('no answer');
    await tester.pump();
    expect(probe.finished, isTrue);

    answer.complete();
    await tester.pump(const Duration(seconds: 5));
    expect(ranLater, isFalse);
    expect(probe.lines.single, startsWith('SCENARIO_FAILED '));
    expect(probe.lines.single, contains('no answer'));
  });
}

void _noFrameTests() {
  testWidgets('a run in a paused app ends with one failed line', (
    tester,
  ) async {
    sendAppToBackground(tester);
    final probe = _run(tester, [_opened]);
    await probe.pumpToEnd();

    expect(probe.starts, 1);
    expect(probe.lines.single, startsWith('SCENARIO_FAILED '));
    expect(probe.lines.single, contains('No frame'));
  });

  testWidgets('a run whose app is paused on the way keeps its shots and ends '
      'with one failed line', (tester) async {
    final probe = _run(tester, [_opened, _opened]);
    await probe.pumpUntil(() => probe.shots.length == 1);
    sendAppToBackground(tester);
    await probe.pumpToEnd();

    expect(probe.lines, hasLength(2));
    expect(probe.lines.last, startsWith('SCENARIO_FAILED '));
    expect(probe.lines.last, contains('No frame'));
  });
}

void _paintingTests() {
  testWidgets('an uncaught error while a frame is painted ends the run without '
      'a shot', (tester) async {
    final painting = Completer<void>();
    var isPainting = false;
    final probe = _run(
      tester,
      [_opened],
      painted: (_) {
        isPainting = true;
        return painting.future;
      },
    );
    await probe.pumpUntil(() => isPainting);
    _reportUncaught('lost picture');
    await tester.pump();
    expect(probe.finished, isTrue);

    painting.complete();
    await tester.pump(const Duration(seconds: 5));
    expect(probe.lines.single, startsWith('SCENARIO_FAILED '));
    expect(probe.lines.single, contains('lost picture'));
  });

  testWidgets('a frame that is never painted ends the run with one failed '
      'line', (tester) async {
    final probe = _run(tester, [
      _opened,
    ], painted: (_) => Completer<void>().future);
    await probe.pumpToEnd();

    expect(probe.lines.single, startsWith('SCENARIO_FAILED '));
    expect(probe.lines.single, contains('No frame was painted'));
  });
}

void _realPaintingTests() {
  testWidgets("a frame the engine never reports ends a run with the app's own "
      'wait for painting with one failed line and no shot', (tester) async {
    final probe = ScenarioProbe(tester);
    probe.capture(() {
      unawaited(
        runScenario(
          ['sample'],
          scenarios: _sampleOf([_opened]),
          start: probe.attach,
        ).whenComplete(() => probe.finished = true),
      );
    });
    await probe.pumpToEnd();

    expect(probe.lines.single, startsWith('SCENARIO_FAILED '));
    expect(probe.lines.single, contains('No frame was painted'));
  });
}

void _endlessStepTests() {
  testWidgets('a step that waits for a frame of a paused app fails the run by '
      'its name', (tester) async {
    final probe = _run(tester, [
      _opened,
      ScenarioStep(
        label: 'Synced',
        action: 'end the sync',
        run: () => WidgetsBinding.instance.endOfFrame,
      ),
    ]);
    await probe.pumpUntil(() => probe.shots.length == 1);
    sendAppToBackground(tester);
    await probe.pumpToEnd();

    expect(probe.lines, hasLength(2));
    expect(probe.lines.last, startsWith('SCENARIO_FAILED '));
    expect(probe.lines.last, contains('end the sync'));
  });
}
