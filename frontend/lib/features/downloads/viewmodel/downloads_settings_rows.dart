import 'package:frontend/features/downloads/viewmodel/download_quality_prompt.dart';
import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/downloads_usage.dart';
import 'package:frontend/services/quality_presets.dart';
import 'package:frontend/services/settings_service.dart';

/// The row of the preset for new downloads, [quality]: null until the settings
/// of this device are read, and while they are unreadable. It cannot be changed
/// until it is known.
SettingsRow downloadQualityRow(
  String? quality, {
  required bool isUnreadable,
  required void Function() onPressed,
}) => ActionRow(
  id: Setting.downloadQuality.key,
  title: downloadQualityName,
  subtitle: 'for new downloads only',
  compactSubtitle: 'new downloads only',
  keywords: const ['bitrate', 'kbps', 'format'],
  label: quality == null ? 'Change' : null,
  value: qualityLabelOrNull(quality),
  lockedReason: isUnreadable ? settingsUnreadableMessage : null,
  onPressed: quality == null ? () {} : onPressed,
);

const _manage = LinkRow(
  id: 'downloads.manage',
  title: 'Manage downloads',
  keywords: ['delete', 'remove', 'offline'],
  destination: OpenDownloads(),
);

/// The rows about the downloads on this device, for the Settings page:
/// the room they take, which carries the link to their page, or that link alone
/// while there is no download. What is not known is null.
List<SettingsRow> downloadsUsageRows(
  DownloadsUsage? usage, {
  required int? volumeBytes,
}) => [
  if (usage == null || usage.trackCount == 0)
    _manage
  else
    ValueRow(
      id: 'downloads.usage',
      title: DownloadsUsage.title,
      subtitle: usage.tracksText,
      keywords: const ['storage', 'space', 'room', 'size'],
      value: usage.roomText(volumeBytes: volumeBytes),
      share: usage.shareOf(volumeBytes: volumeBytes),
      link: _manage,
    ),
];
