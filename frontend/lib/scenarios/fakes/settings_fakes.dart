import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/library_tool.dart';
import 'package:frontend/services/library_tools.dart';
import 'package:frontend/services/settings_service.dart';

/// The settings of this device in memory, and the rows that features would add
/// to the Settings page for them.
class ScenarioSettings extends SettingsNotifier {
  @override
  Future<AppSettings> build() async =>
      const AppSettings().withValue(Setting.downloadQuality, '192');

  @override
  Future<void> set<T extends Object>(Setting<T> setting, T value) async =>
      state = AsyncData(state.requireValue.withValue(setting, value));

  static List<Override> get overrides => [
    settingsProvider.overrideWith(ScenarioSettings.new),
    libraryToolsProvider.overrideWithValue(LibraryTool.values),
    contributedSettingsRowsProvider.overrideWithValue(_rows),
  ];
}

void _ignore() {}

final Map<SettingsSection, List<SettingsRow>> _rows = {
  SettingsSection.downloads: [
    ChoiceRow(
      Setting.downloadQuality,
      title: 'Download quality',
      subtitle: 'new downloads only',
      values: const ['original', '192'],
      labelOf: (value) => value == '192' ? '192 kbps' : 'Original (FLAC)',
    ),
    const SwitchRow(
      Setting.notifyStaleDownloads,
      title: 'Notify about changes',
      subtitle: 'When a downloaded track changes',
      keywords: ['download'],
    ),
    const ValueRow(
      id: 'downloads.size',
      title: 'On this device',
      subtitle: '70 tracks downloaded at 192 kbps',
      keywords: ['download'],
      value: '352 MB of 32 GB',
      share: 0.011,
    ),
  ],
  SettingsSection.home: const [
    SwitchRow(
      Setting.showRediscover,
      title: 'Rediscover',
      subtitle: 'Albums not played for a while',
    ),
  ],
  SettingsSection.appearance: const [
    SwitchRow(
      Setting.batterySaver,
      title: 'Battery saver',
      lockedReason: 'The battery saver of this phone is on.',
    ),
  ],
  SettingsSection.syncAndStorage: const [
    LinkRow(
      id: 'notifications',
      title: 'Notifications',
      subtitle: '3 need your attention',
      destination: OpenDownloads(),
    ),
  ],
  SettingsSection.serverAndAccount: const [
    ActionRow(id: 'signOut', title: 'Sign out', onPressed: _ignore),
  ],
  SettingsSection.about: const [
    ValueRow(id: 'version', title: 'Version', value: '1.0.0'),
  ],
};
