import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:frontend/models/app/destination.dart';
import 'package:frontend/scenarios/log_lines.dart';
import 'package:frontend/scenarios/painted_frame.dart';
import 'package:frontend/scenarios/scenario.dart';
import 'package:frontend/services/activity/activity_registration.dart';
import 'package:frontend/services/allowed_motion.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:frontend/ui/app_theme.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/page_frame_scope.dart';
import 'package:frontend/ui/design/panel_area.dart';
import 'package:frontend/ui/design/tokens.dart';
import 'package:frontend/ui/shell/app_root.dart';

/// How long the screen stays still after each `SCENARIO_SHOT` line.
const scenarioHold = Duration(seconds: 2);

// A screen that never stops animating, such as a spinner, is captured anyway.
const _settleCap = Duration(seconds: 2);

// A phone whose screen is locked draws no frame, so a wait for one never ends.
const _longestWait = Duration(seconds: 10);

/// The scenario name in the launch arguments. Throws [FormatException] unless
/// [args] holds exactly one name that is not blank.
String scenarioNameFrom(List<String> args) {
  if (args.length != 1 || args.single.trim().isEmpty) {
    throw FormatException('Pass exactly one scenario name, got $args');
  }
  return args.single;
}

/// Throws [FormatException], naming [name] and the known names, when no
/// scenario is called [name].
Scenario scenarioNamed(List<Scenario> scenarios, String name) {
  for (final scenario in scenarios) {
    if (scenario.name == name) return scenario;
  }
  final known = scenarios.map((s) => s.name).join(', ');
  throw FormatException("No scenario is called '$name'. Known: $known");
}

/// [screen] under its overrides, in the themes of the app and with no debug
/// banner. It stands in an [AppRoot], which shows the questions and toasts and
/// hands the destinations to the opener of [screen]. The page stands on the
/// ground of the theme. The parts of the design layer do not move, whatever the
/// settings are. Another [screen] is another app, with nothing left of the one
/// before.
Widget scenarioApp(ScenarioScreen screen) => ProviderScope(
  key: ObjectKey(screen),
  overrides: [
    ...screen.overrides,
    // Its sources read the database and the server.
    activitySourcesProvider.overrideWithValue(const []),
    allowedMotionProvider.overrideWith((ref) {
      final asSet = allowedMotionBy(
        ref.watch(settingsProvider),
        systemReducesMotion: false,
      );
      return AllowedMotion(
        rain: false,
        animations: false,
        visualizer: false,
        reduceMotion: asSet.reduceMotion,
        stoppedBy: asSet.stoppedBy,
      );
    }),
  ],
  child: MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: appTheme(),
    // On a phone the initial route is the scenario name, not a page, and
    // Flutter refuses `home` beside onGenerateInitialRoutes.
    routes: {Navigator.defaultRouteName: (_) => _rootOf(screen)},
    onGenerateInitialRoutes: (_) => [
      MaterialPageRoute<void>(builder: (_) => _rootOf(screen)),
    ],
    builder: (_, navigator) =>
        OsmlTheme(tokens: OsmlTokens.dark, child: navigator!),
  ),
);

Widget _rootOf(ScenarioScreen screen) => AppRoot(child: _Frame(screen));

/// Stands in for the frame of the app, without any bars.
class _Frame extends StatefulWidget {
  const _Frame(this.screen);

  final ScenarioScreen screen;

  @override
  State<_Frame> createState() => _FrameState();
}

class _FrameState extends State<_Frame> {
  final _area = PanelArea();

  @override
  void dispose() {
    _area.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PageFrameScope(
    panelArea: _area,
    child: _FrameContent(widget.screen, area: _area),
  );
}

/// Is a widget of its own because the opener takes a context that is below the
/// [PageFrameScope].
class _FrameContent extends ConsumerStatefulWidget {
  const _FrameContent(this.screen, {required this.area});

  final ScenarioScreen screen;
  final PanelArea area;

  @override
  ConsumerState<_FrameContent> createState() => _FrameContentState();
}

class _FrameContentState extends ConsumerState<_FrameContent> {
  late final DestinationOpener _opener =
      widget.screen.opener?.call(context, ref) ?? const _NoOpener();

  @override
  Widget build(BuildContext context) => FrameRegistration(
    opener: _opener,
    area: widget.area,
    child: ColoredBox(
      color: context.osml.color(.background),
      child: widget.screen.home,
    ),
  );
}

/// Reports each destination as an error, which fails the run.
class _NoOpener implements DestinationOpener {
  const _NoOpener();

  @override
  bool takesPlaceOfScreen(Destination destination) => false;

  @override
  void open(Destination destination) => FlutterError.reportError(
    FlutterErrorDetails(
      exception: _Failure(
        'The scenario has no opener for ${destination.runtimeType}',
      ),
      library: 'the scenario runner',
    ),
  );
}

/// Opens the scenario named by [args], shows it through [start] and plays its
/// steps in order. For each step: await `run`, wait until the result is painted
/// and its animations have ended, `print` the shot line, then wait
/// [scenarioHold]. The run ends with exactly one of [scenarioDoneLine] or one
/// failed line, and nothing after it. [painted] stands in for [framePainted].
///
/// A failure is: not a [debug] build, bad [args], an unknown name, no steps, a
/// step that throws, a destination without an opener, a step or a frame that
/// takes longer than ten seconds, as in a paused app, or an error that reaches
/// `FlutterError.onError` or `PlatformDispatcher.onError` while the run lasts.
/// Such an error ends the run at once, also in the middle of a step. It never
/// completes with an error, and it puts both handlers back before completing.
/// Outside a debug build nothing is opened or started.
Future<void> runScenario(
  List<String> args, {
  required List<Scenario> scenarios,
  void Function(Widget app) start = runApp,
  Future<void> Function(int frame)? painted,
  bool debug = kDebugMode,
}) async {
  final waits = _Waits();
  final dispatcher = PlatformDispatcher.instance;
  final previous = FlutterError.onError;
  final previousUncaught = dispatcher.onError;
  FlutterError.onError = (details) {
    waits.fail(details.exceptionAsString());
    previous?.call(details);
  };
  dispatcher.onError = (error, stack) {
    waits.fail('$error');
    return previousUncaught?.call(error, stack) ?? false;
  };
  String? failure;
  try {
    if (!debug) throw const _Failure('Scenarios run in a debug build only');
    final scenario = scenarioNamed(scenarios, scenarioNameFrom(args));
    await _play(scenario, start, painted, waits);
  } on FormatException catch (e) {
    failure = e.message;
  } on Object catch (e) {
    failure = '$e';
  } finally {
    FlutterError.onError = previous;
    dispatcher.onError = previousUncaught;
  }
  _log(failure == null ? scenarioDoneLine : scenarioFailedLine(failure));
}

Future<void> _play(
  Scenario scenario,
  void Function(Widget app) start,
  Future<void> Function(int frame)? painted,
  _Waits waits,
) async {
  final screen = scenario.open();
  if (screen.steps.isEmpty) {
    throw _Failure("Scenario '${scenario.name}' has no steps");
  }
  start(scenarioApp(screen));
  await _drawn(painted, waits);
  for (final step in screen.steps) {
    await waits.until(
      _act(step),
      ifLate: "'${step.action}' did not end in time",
    );
    await _drawn(painted, waits);
    _log(scenarioShotLine(label: step.label, action: step.action));
    await waits.hold();
  }
}

Future<void> _act(ScenarioStep step) async {
  try {
    await step.run?.call();
  } on Object catch (e) {
    throw _Failure("'${step.action}' failed: $e");
  }
}

Future<void> _drawn(
  Future<void> Function(int frame)? painted,
  _Waits waits,
) async {
  final binding = WidgetsBinding.instance;
  var capped = false;
  final cap = Timer(_settleCap, () => capped = true);
  final waited = Completer<void>();
  try {
    do {
      await waits.until(binding.endOfFrame, ifLate: 'No frame was drawn');
    } while (binding.hasScheduledFrame && !capped);
    final frame = binding.platformDispatcher.frameData.frameNumber;
    await waits.until(
      painted?.call(frame) ?? framePainted(frame, calledOff: waited.future),
      ifLate: 'No frame was painted',
    );
  } finally {
    cap.cancel();
    waited.complete();
  }
}

/// What a run waits for. The first error that is told to [fail] ends the wait
/// that is on, and each later one, with a [_Failure].
class _Waits {
  _Waits() {
    // An error may come while nothing waits.
    _error.future.ignore();
  }

  final _error = Completer<void>();

  void fail(String reason) {
    if (!_error.isCompleted) _error.completeError(_Failure(reason));
  }

  /// Waits for [work], which fails with [ifLate] after [_longestWait].
  Future<void> until(Future<void> work, {required String ifLate}) => Future.any(
    [_error.future, work],
  ).timeout(_longestWait, onTimeout: () => throw _Failure(ifLate));

  /// Waits for [scenarioHold].
  Future<void> hold() => _error.future.timeout(scenarioHold, onTimeout: () {});
}

void _log(String line) {
  // Reason: the scenario runner reads these lines from logcat.
  // ignore: avoid_print
  print(line);
}

class _Failure implements Exception {
  const _Failure(this.reason);
  final String reason;

  @override
  String toString() => reason;
}
