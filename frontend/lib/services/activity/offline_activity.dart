import 'package:frontend/models/activity/activity_item.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/models/server_blocked_reason.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/library_tools_pages.dart';
import 'package:riverpod/riverpod.dart';

const _id = 'offline';

/// The server cannot be reached. A blocked server also turns the app offline,
/// but has an item of its own.
final offlineActivityProvider = Provider<List<ActivityItem>>((ref) {
  if (!ref.watch(offlineModeProvider) || ref.watch(_blockedProvider)) {
    return const [];
  }
  final downloaded = ref.watch(downloadedStatsProvider).value?.trackCount;
  return [
    ActivityItem(
      id: _id,
      kind: ActivityKind.offline,
      severity: ActivitySeverity.warning,
      title: 'Offline',
      detail: _whatCanPlay(downloaded),
      destination: const OpenLibrary(downloadedOnly: true),
      endedTitle: 'The server can be reached again',
      isWork: false,
    ),
  ];
});

/// While the server is blocked its item stands for this one.
final offlineWithdrawnIdsProvider = Provider<Set<String>>(
  (ref) => {if (ref.watch(_blockedProvider)) _id},
);

final _blockedProvider = Provider<bool>(
  (ref) =>
      ref.watch(libraryToolsServerBlockedProvider) != ServerBlockedReason.none,
);

/// [downloaded] is null while the number of downloaded tracks is not known.
String _whatCanPlay(int? downloaded) => switch (downloaded) {
  null => 'Only downloaded tracks can play',
  0 => 'Nothing is downloaded, so nothing can play',
  _ =>
    'Only the '
        '${countText(downloaded, '1 downloaded track', 'downloaded tracks')} '
        'can play',
};
