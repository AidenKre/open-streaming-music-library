import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/downloads_usage.dart';

const _manage = LinkRow(
  id: 'downloads.manage',
  title: 'Manage downloads',
  keywords: ['delete', 'remove', 'offline'],
  destination: OpenDownloads(),
);

/// The rows about the downloads in the Downloads section of the Settings page:
/// the room they take, which carries the link to their page, or that link alone
/// while there is no download. What is not known is null.
List<SettingsRow> downloadsSettingsRows(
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
