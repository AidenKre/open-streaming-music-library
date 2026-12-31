import 'package:frontend/services/settings_service.dart';
import 'package:frontend/ui/settings/device_setting_rows.dart';
import 'package:frontend/ui/settings/settings_section.dart';

/// Which of Home's hideable sections are shown.
final homeSettings = SettingsSection(
  id: 'home',
  title: 'Home',
  rows: [
    SettingsRow(
      build: (_) =>
          const SettingSwitch(Setting.showRediscover, title: 'Show Rediscover'),
    ),
    SettingsRow(
      build: (_) => const SettingSwitch(
        Setting.showMoreFromArtists,
        title: 'Show More from your artists',
      ),
    ),
  ],
);
