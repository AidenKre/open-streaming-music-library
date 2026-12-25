import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/settings/settings.dart';
import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:frontend/scenarios/fakes/settings_fakes.dart';
import 'package:frontend/scenarios/press.dart';
import 'package:frontend/scenarios/scenario.dart';
import 'package:frontend/services/app_settings.dart';
import 'package:frontend/ui/shell/destination_switch.dart';

/// `settings`: the Settings page with its real view model. The first shot,
/// 'Settings', is the page as it opens. For 'Switched' the notices about
/// changed downloads are turned off. 'Found' and 'Nothing found' are searches,
/// and 'All again' is the page with its field emptied. For 'Choices' the
/// qualities of downloads are opened.
List<Scenario> settingsScenarios() => const [
  Scenario(name: 'settings', open: _settings),
];

ScenarioScreen _settings() {
  late WidgetRef ref;
  ScenarioStep step(
    String label,
    String action,
    void Function(SettingsCommands commands) run,
  ) => ScenarioStep(
    label: label,
    action: action,
    run: () async => run(ref.read(settingsCommandsProvider)),
  );

  return ScenarioScreen(
    home: openSettings(),
    overrides: ScenarioSettings.overrides,
    opener: (context, openerRef) {
      ref = openerRef;
      return SwitchOpener(context, ref);
    },
    steps: [
      const ScenarioStep(label: 'Settings', action: 'open'),
      step(
        'Switched',
        'turn a switch off',
        (commands) => commands.toggle(Setting.notifyStaleDownloads.key),
      ),
      step('Found', 'search', (commands) => commands.search('download')),
      step(
        'Nothing found',
        'search in vain',
        (commands) => commands.search('echo'),
      ),
      step('All again', 'empty the field', (commands) => commands.search('')),
      step(
        'Choices',
        'open the choices',
        (_) => pressButton(settingsRowKey(Setting.downloadQuality.key)),
      ),
    ],
  );
}
