import 'dart:async';

import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/library_tool.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/library_tools.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:riverpod/riverpod.dart';

/// Made-up settings of this device, and the rows that features would add to the
/// Settings page for them.
///
/// A setting that is changed holds, and nothing is stored on the device. [rows]
/// stands for the made-up rows where it is given.
List<Override> settingsOverrides({Override? rows}) => [
  settingsProvider.overrideWith(_SettingsInMemory.new),
  sharedPreferencesProvider.overrideWith((_) => Completer<Never>().future),
  libraryToolsProvider.overrideWithValue(LibraryTool.values),
  rows ?? contributedSettingsRowsProvider.overrideWithValue(_rows),
];

class _SettingsInMemory extends SettingsNotifier {
  @override
  Future<AppSettings> build() async =>
      const AppSettings().withValue(Setting.downloadQuality, '192');

  @override
  Future<void> set<T extends Object>(Setting<T> setting, T value) async =>
      state = AsyncData(state.requireValue.withValue(setting, value));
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
      link: LinkRow(
        id: 'downloads.manage',
        title: 'Manage downloads',
        destination: OpenDownloads(),
      ),
    ),
  ],
  SettingsSection.home: const [
    SwitchRow(
      Setting.showRediscover,
      title: 'Rediscover',
      subtitle: 'Albums not played for a while',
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
