import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/settings/settings.dart';
import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:frontend/models/app/sync_line.dart';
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
///
/// `settings_sync`: the page with its own rows only. 'Up to date' is how it
/// opens. Sync now is pressed for 'Syncing', and for 'Sync failed' the server
/// does not answer; a sync that ends well follows for 'Synced'. For 'Cleared'
/// the cover cache is emptied. 'Restored' and 'Offline' are what turns Sync now
/// off.
///
/// `settings_appearance`: the page with the rows of Appearance at its top. 'As
/// set' is how it opens. The light theme is chosen for 'Light'; then rain is
/// turned off for 'Rain off', battery saver on for 'Saving', and reduce motion
/// on for 'Reduced', each of which holds rain. For 'Themes' the themes are
/// opened.
List<Scenario> settingsScenarios() => const [
  Scenario(name: 'settings', open: _settings),
  Scenario(name: 'settings_sync', open: _settingsSync),
  Scenario(name: 'settings_appearance', open: _settingsAppearance),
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
    overrides: settingsOverrides(),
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

ScenarioScreen _settingsSync() {
  final sync = ScenarioSync();
  ScenarioStep step(String label, String action, void Function() run) =>
      ScenarioStep(label: label, action: action, run: () async => run());

  return ScenarioScreen(
    home: openSettings(),
    overrides: settingsOverrides(
      rows: contributedSettingsRowsProvider.overrideWithValue(const {}),
      sync: sync,
    ),
    opener: SwitchOpener.new,
    steps: [
      const ScenarioStep(label: 'Up to date', action: 'open'),
      step(
        'Syncing',
        'press Sync now',
        () => pressButton(settingsRowKey('syncAndStorage.library')),
      ),
      step('Sync failed', 'get no answer', sync.failCheck),
      ScenarioStep(
        label: 'Synced',
        action: 'end another sync well',
        run: () async {
          sync.line = const SyncingLine();
          await WidgetsBinding.instance.endOfFrame;
          sync.line = const NoSyncLine();
        },
      ),
      step(
        'Cleared',
        'clear the covers',
        () => pressButton(settingsRowKey('syncAndStorage.covers')),
      ),
      step(
        'Restored',
        'restore the server',
        () => sync.line = const ServerRestoredLine(),
      ),
      step('Offline', 'go offline', sync.goOffline),
    ],
  );
}

ScenarioScreen _settingsAppearance() {
  late WidgetRef ref;
  final stored = ValueNotifier(const AppSettings());
  ScenarioStep turnOver(String label, Setting<bool> setting) => ScenarioStep(
    label: label,
    action: 'turn over ${setting.name}',
    run: () async {
      ref.read(settingsCommandsProvider).toggle(setting.key);
      final settings = stored.value;
      stored.value = settings.withValue(setting, !settings.get(setting));
    },
  );

  return ScenarioScreen(
    home: openSettings(),
    overrides: settingsOverrides(
      rows: contributedSettingsRowsProvider.overrideWithValue(const {}),
      stored: stored,
    ),
    opener: (context, openerRef) {
      ref = openerRef;
      return SwitchOpener(context, ref);
    },
    steps: [
      const ScenarioStep(label: 'As set', action: 'open'),
      ScenarioStep(
        label: 'Light',
        action: 'choose the light theme',
        run: () async {
          const light = AppThemeChoice.light;
          ref
              .read(settingsCommandsProvider)
              .choose(Setting.theme.key, light.index);
          stored.value = stored.value.withValue(Setting.theme, light);
        },
      ),
      turnOver('Rain off', Setting.rain),
      turnOver('Saving', Setting.batterySaver),
      turnOver('Reduced', Setting.reduceMotion),
      ScenarioStep(
        label: 'Themes',
        action: 'open the themes',
        run: () async => pressButton(settingsRowKey(Setting.theme.key)),
      ),
    ],
  );
}
