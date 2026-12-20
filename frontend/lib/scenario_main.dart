// Debug-only entry point for scripted phone runs:
//   flutter build apk --debug -t lib/scenario_main.dart
//   adb shell am start -W -S -n com.example.frontend/.MainActivity \
//       --es route <scenario name>
// The name arrives as the initial route, so `--esa dart_entrypoint_args` does
// not work: audio_service starts its cached engine without the launch arguments
// and `args` is empty.
import 'package:flutter/widgets.dart';

import 'package:frontend/scenarios/all_scenarios.dart';
import 'package:frontend/scenarios/runner.dart';

Future<void> main(List<String> args) async {
  final binding = WidgetsFlutterBinding.ensureInitialized();
  final route = binding.platformDispatcher.defaultRouteName;
  await runScenario(
    args.isEmpty && route != Navigator.defaultRouteName ? [route] : args,
    scenarios: allScenarios(),
  );
}
