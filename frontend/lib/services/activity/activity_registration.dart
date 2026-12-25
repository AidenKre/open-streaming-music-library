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

/// The adapter of [kind]: its items whose condition holds now and, if it
/// withdraws any, the ids it withdraws now.
({Provider<List<ActivityItem>> items, Provider<Set<String>>? withdrawnIds})
_adapterOf(ActivityKind kind) => switch (kind) {
  ActivityKind.upload => (
    items: uploadActivityProvider,
    withdrawnIds: uploadWithdrawnIdsProvider,
  ),
  ActivityKind.deletion => (
    items: deletionActivityProvider,
    withdrawnIds: deletionWithdrawnIdsProvider,
  ),
  ActivityKind.conversion => (
    items: conversionActivityProvider,
    withdrawnIds: null,
  ),
  ActivityKind.download => (
    items: downloadActivityProvider,
    withdrawnIds: null,
  ),
  ActivityKind.batchEdit => (
    items: batchEditActivityProvider,
    withdrawnIds: null,
  ),
  ActivityKind.offline => (
    items: offlineActivityProvider,
    withdrawnIds: offlineWithdrawnIdsProvider,
  ),
  ActivityKind.serverBlocked => (
    items: serverBlockedActivityProvider,
    withdrawnIds: null,
  ),
  ActivityKind.librarySync => (
    items: librarySyncActivityProvider,
    withdrawnIds: librarySyncWithdrawnIdsProvider,
  ),
  ActivityKind.staleDownloads => (
    items: staleDownloadsActivityProvider,
    withdrawnIds: staleDownloadsWithdrawnIdsProvider,
  ),
  ActivityKind.editsToAnswer => (
    items: editsToAnswerActivityProvider,
    withdrawnIds: null,
  ),
  ActivityKind.waitingEdits => (
    items: waitingEditsActivityProvider,
    withdrawnIds: null,
  ),
  ActivityKind.possibleDuplicates => (
    items: possibleDuplicatesActivityProvider,
    withdrawnIds: null,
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
      if (_adapterOf(kind) case (
        :final items,
        :final withdrawnIds?,
      ) when sources.contains(items))
        ...ref.watch(withdrawnIds),
  };
});
