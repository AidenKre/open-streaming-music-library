// Debug-only entry point for scripted phone runs:
//   flutter build apk --debug -t lib/scenario_main.dart
//   adb shell am start -W -S -n com.example.frontend/.MainActivity \
//       --esa dart_entrypoint_args <scenario name>
import 'package:flutter/widgets.dart';

import 'package:frontend/scenarios/all_scenarios.dart';
import 'package:frontend/scenarios/runner.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  await runScenario(args, scenarios: allScenarios());
}
