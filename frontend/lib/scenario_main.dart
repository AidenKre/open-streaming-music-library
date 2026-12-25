// Debug-only entry point for scripted phone runs. A runner starts it like this:
//   flutter build apk --debug -t lib/scenario_main.dart
//   adb shell am start -W -S -n com.example.frontend/.MainActivity \
//       --es route <scenario name>
// Pass the name as the `route` extra, not as `--esa dart_entrypoint_args`:
// audio_service starts its cached engine without the launch arguments, so
// `args` is empty and the name is read from the initial route.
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
