import 'dart:async';

import 'package:flutter/material.dart';
import 'package:frontend/services/quality_presets.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:frontend/ui/settings/device_setting_rows.dart';
import 'package:frontend/ui/settings/settings_section.dart';

final downloadsSettings = SettingsSection(
  id: 'downloads',
  title: 'Downloads',
  rows: [SettingsRow(build: (_) => const _DownloadQualityRow())],
);

final notificationSettings = SettingsSection(
  id: 'notifications',
  title: 'Notifications',
  rows: [
    SettingsRow(
      build: (_) => const SettingSwitch(
        Setting.notifyStaleDownloads,
        title: 'Notify about changed downloads',
        subtitle:
            'Show a banner when a track you downloaded changes on the '
            'server (audio, tags, or artwork).',
      ),
    ),
  ],
);

class _DownloadQualityRow extends StatelessWidget {
  const _DownloadQualityRow();

  @override
  Widget build(BuildContext context) {
    return SettingsValue(
      builder: (context, ref, settings) {
        return ListTile(
          title: const Text('Download quality'),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              DropdownButton<String>(
                isExpanded: true,
                value: settings.get(Setting.downloadQuality),
                items: [
                  for (final q in qualityPresets)
                    DropdownMenuItem(value: q, child: Text(qualityLabel(q))),
                ],
                onChanged: (value) {
                  if (value != null) {
                    unawaited(
                      saveSetting(context, ref, Setting.downloadQuality, value),
                    );
                  }
                },
              ),
              const SizedBox(height: 4),
              const Text(
                'Changing the download quality only affects future downloads — '
                'existing downloads stay as-is.',
                style: TextStyle(fontSize: 12),
              ),
            ],
          ),
        );
      },
    );
  }
}
