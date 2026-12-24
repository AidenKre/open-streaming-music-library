import 'package:frontend/models/activity/activity_item.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/services/library_sync_status.dart';
import 'package:riverpod/riverpod.dart';

const _refusedId = 'library:sync';
const _restoredId = 'library:restored';

/// The library cannot sync until the server is repaired or this device is
/// reset.
final librarySyncActivityProvider = Provider<List<ActivityItem>>(
  (ref) => [?ref.watch(_librarySyncItemProvider)],
);

/// While the library cannot sync, no earlier problem may stand as over. A sync
/// that failed in a way that another try can help has no item of its own.
final librarySyncWithdrawnIdsProvider = Provider<Set<String>>(
  (ref) => switch (ref.watch(syncLineProvider)) {
    NoSyncLine() || SyncingLine() => const {},
    SyncFailedLine() => const {_refusedId, _restoredId},
    SyncRefusedLine() => const {_restoredId},
    ServerRestoredLine() => const {_refusedId},
  },
);

/// Keeps the item while the sync line cannot tell whether the last problem is
/// over: while the next sync runs, and while offline.
class _LibrarySyncItem extends Notifier<ActivityItem?> {
  @override
  ActivityItem? build() {
    final offline = ref.watch(offlineModeProvider);
    return switch (ref.watch(syncLineProvider)) {
      NoSyncLine() => offline ? stateOrNull : null,
      SyncingLine() => stateOrNull,
      SyncFailedLine() => null,
      SyncRefusedLine(:final message) => _item(
        id: _refusedId,
        detail: message,
        destination: const OpenSyncDiagnostics(),
        endedTitle: 'The library syncs again',
      ),
      ServerRestoredLine(:final message) => _item(
        id: _restoredId,
        detail: message,
        destination: const OpenSettings(),
        endedTitle: 'This device can sync again',
      ),
    };
  }
}

final _librarySyncItemProvider =
    NotifierProvider<_LibrarySyncItem, ActivityItem?>(_LibrarySyncItem.new);

ActivityItem _item({
  required String id,
  required String? detail,
  required Destination destination,
  required String endedTitle,
}) => ActivityItem(
  id: id,
  kind: ActivityKind.librarySync,
  severity: ActivitySeverity.error,
  title: SyncFailedLine.sentence,
  detail: detail,
  destination: destination,
  endedTitle: endedTitle,
  isWork: false,
);
