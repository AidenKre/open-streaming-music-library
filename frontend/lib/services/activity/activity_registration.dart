import 'package:frontend/models/activity/activity_item.dart';
import 'package:frontend/services/activity/batch_edit_activity.dart';
import 'package:frontend/services/activity/conversion_activity.dart';
import 'package:frontend/services/activity/download_activity.dart';
import 'package:frontend/services/activity/library_sync_activity.dart';
import 'package:frontend/services/activity/offline_activity.dart';
import 'package:frontend/services/activity/pending_edits_activity.dart';
import 'package:frontend/services/activity/server_blocked_activity.dart';
import 'package:frontend/services/activity/stale_downloads_activity.dart';
import 'package:frontend/services/activity/upload_activity.dart';
import 'package:frontend/services/deletion/deletion_activity.dart';
import 'package:riverpod/riverpod.dart';

/// What reports the items of one kind to the feed.
class _Adapter {
  const _Adapter(this.items, {this.withdrawnIds, this.onBannerClosed});

  /// Those whose condition holds now.
  final Provider<List<ActivityItem>> items;

  /// The ids it withdraws now; null when it never does.
  final Provider<Set<String>>? withdrawnIds;

  /// Is told the id of an item whose banner was closed; null when it does not
  /// ask.
  final Provider<void Function(String id)>? onBannerClosed;
}

_Adapter _adapterOf(ActivityKind kind) => switch (kind) {
  ActivityKind.upload => _Adapter(
    uploadActivityProvider,
    withdrawnIds: uploadWithdrawnIdsProvider,
    onBannerClosed: uploadBannerClosedProvider,
  ),
  ActivityKind.deletion => _Adapter(
    deletionActivityProvider,
    withdrawnIds: deletionWithdrawnIdsProvider,
  ),
  ActivityKind.conversion => _Adapter(conversionActivityProvider),
  ActivityKind.download => _Adapter(downloadActivityProvider),
  ActivityKind.batchEdit => _Adapter(batchEditActivityProvider),
  ActivityKind.offline => _Adapter(
    offlineActivityProvider,
    withdrawnIds: offlineWithdrawnIdsProvider,
  ),
  ActivityKind.serverBlocked => _Adapter(serverBlockedActivityProvider),
  ActivityKind.librarySync => _Adapter(
    librarySyncActivityProvider,
    withdrawnIds: librarySyncWithdrawnIdsProvider,
  ),
  ActivityKind.staleDownloads => _Adapter(
    staleDownloadsActivityProvider,
    withdrawnIds: staleDownloadsWithdrawnIdsProvider,
  ),
  ActivityKind.editsToAnswer => _Adapter(editsToAnswerActivityProvider),
  ActivityKind.waitingEdits => _Adapter(waitingEditsActivityProvider),
  ActivityKind.possibleDuplicates => _Adapter(
    possibleDuplicatesActivityProvider,
  ),
};

/// The items of every kind's adapter, in the order of [ActivityKind].
final activitySourcesProvider = Provider<List<Provider<List<ActivityItem>>>>(
  (ref) => [for (final kind in ActivityKind.values) _adapterOf(kind).items],
);

/// The ids of the items that may not stand in the feed now, not even as over,
/// from the adapters in [activitySourcesProvider].
final activityWithdrawnIdsProvider = Provider<Set<String>>((ref) {
  final sources = ref.watch(activitySourcesProvider);
  return {
    for (final kind in ActivityKind.values)
      if (_adapterOf(kind) case _Adapter(
        :final items,
        :final withdrawnIds?,
      ) when sources.contains(items))
        ...ref.watch(withdrawnIds),
  };
});

/// Tells the adapter of an item, if it is one in [activitySourcesProvider],
/// that the person closed the item's banner.
final activityBannerClosedProvider = Provider<void Function(ActivityItem)>((
  ref,
) {
  final sources = ref.watch(activitySourcesProvider);
  return (item) {
    if (_adapterOf(item.kind) case _Adapter(
      :final items,
      :final onBannerClosed?,
    ) when sources.contains(items)) {
      ref.read(onBannerClosed)(item.id);
    }
  };
});
