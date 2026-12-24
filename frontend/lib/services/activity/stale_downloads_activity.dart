import 'package:frontend/models/activity/activity_item.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/condition_texts.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:frontend/services/stale_downloads_provider.dart';
import 'package:riverpod/riverpod.dart';

const _id = 'download:stale';

/// Downloads whose track changed on the server, while the user wants to be
/// told of them.
final staleDownloadsActivityProvider = Provider<List<ActivityItem>>((ref) {
  if (!ref.watch(_notifyProvider)) return const [];
  final count = ref.watch(staleDownloadsProvider).value?.length ?? 0;
  return [
    if (count > 0)
      ActivityItem(
        id: _id,
        kind: ActivityKind.staleDownloads,
        severity: ActivitySeverity.info,
        title: staleDownloadsBannerLabel(count),
        destination: const OpenDownloads(),
        endedTitle: 'No changed downloads to review',
        isWork: false,
      ),
  ];
});

/// Not wanting to be told does not make the downloads current.
final staleDownloadsWithdrawnIdsProvider = Provider<Set<String>>(
  (ref) => {if (!ref.watch(_notifyProvider)) _id},
);

final _notifyProvider = Provider<bool>(
  (ref) => ref.watch(settingsProvider).get(Setting.notifyStaleDownloads),
);
