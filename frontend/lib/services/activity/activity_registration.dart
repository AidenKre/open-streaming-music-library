import 'package:frontend/models/activity/activity_item.dart';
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

/// The adapter of [kind], which gives its items whose condition holds now.
Provider<List<ActivityItem>> _sourceOf(ActivityKind kind) => switch (kind) {
  ActivityKind.upload => uploadActivityProvider,
  ActivityKind.deletion => deletionActivityProvider,
  ActivityKind.conversion => conversionActivityProvider,
  ActivityKind.download => downloadActivityProvider,
  ActivityKind.offline => offlineActivityProvider,
  ActivityKind.serverBlocked => serverBlockedActivityProvider,
  ActivityKind.librarySync => librarySyncActivityProvider,
  ActivityKind.staleDownloads => staleDownloadsActivityProvider,
  ActivityKind.editsToAnswer => editsToAnswerActivityProvider,
  ActivityKind.waitingEdits => waitingEditsActivityProvider,
  ActivityKind.possibleDuplicates => possibleDuplicatesActivityProvider,
};

/// The adapter of every kind, in the order of [ActivityKind].
final activitySourcesProvider = Provider<List<Provider<List<ActivityItem>>>>(
  (ref) => [for (final kind in ActivityKind.values) _sourceOf(kind)],
);

/// The ids an adapter withdraws now, for each adapter that withdraws any.
final Map<Provider<List<ActivityItem>>, Provider<Set<String>>> _withdrawnBy = {
  offlineActivityProvider: offlineWithdrawnIdsProvider,
  librarySyncActivityProvider: librarySyncWithdrawnIdsProvider,
  staleDownloadsActivityProvider: staleDownloadsWithdrawnIdsProvider,
};

/// The ids of the items that may not stand in the feed now, not even as over,
/// from the adapters in [activitySourcesProvider].
final activityWithdrawnIdsProvider = Provider<Set<String>>(
  (ref) => {
    for (final source in ref.watch(activitySourcesProvider))
      if (_withdrawnBy[source] case final withdrawn?) ...ref.watch(withdrawn),
  },
);
