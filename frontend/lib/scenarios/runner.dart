import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'package:frontend/scenarios/scenario.dart';

/// How long the screen stays still after each `SCENARIO_SHOT` line.
const scenarioHold = Duration(seconds: 2);

/// The scenario name in the launch arguments. Throws [FormatException] unless
/// [args] holds exactly one name that is not blank.
String scenarioNameFrom(List<String> args) => throw UnimplementedError();

/// Throws [FormatException], naming [name] and the known names, when no
/// scenario is called [name].
Scenario scenarioNamed(List<Scenario> scenarios, String name) =>
    throw UnimplementedError();

/// [screen] under its overrides, themed like the app, without a debug banner.
Widget scenarioApp(ScenarioScreen screen) => throw UnimplementedError();

/// Opens the scenario named by [args], shows it through [start] and plays its
/// steps in order. For each step: await `run`, wait until a frame has drawn
/// the result, `print` the shot line, then wait [scenarioHold]. The run ends
/// with exactly one of [scenarioDoneLine] or one failed line, and nothing
/// after it.
///
/// A failure is: not a [debug] build, bad [args], an unknown name, no steps, a
/// step that throws, or an error reported to `FlutterError.onError` while the
/// run lasts. It never completes with an error, and it puts
/// `FlutterError.onError` back before completing. Outside a debug build
/// nothing is opened or started.
Future<void> runScenario(
  List<String> args, {
  required List<Scenario> scenarios,
  void Function(Widget app) start = runApp,
  bool debug = kDebugMode,
}) => throw UnimplementedError();
