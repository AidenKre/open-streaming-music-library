import 'package:frontend/models/activity/activity_item.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/condition_texts.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/services/library_sync_status.dart';
import 'package:riverpod/riverpod.dart';

/// Why no further sync can help. Each is an item of its own in the feed.
enum _SyncProblem {
  refused(
    id: 'library:sync',
    destination: OpenSyncDiagnostics(),
    endedTitle: 'The library syncs again',
  ),
  serverRestored(
    id: 'library:restored',
    destination: OpenSettings(),
    endedTitle: 'This device can sync again',
  ),
  listensRestored(
    id: 'history:restored',
    title: historyNotSyncedMessage,
    destination: OpenSettings(),
    endedTitle: 'Your listening history syncs again',
  );

  const _SyncProblem({
    required this.id,
    this.title = SyncFailedLine.sentence,
    required this.destination,
    required this.endedTitle,
  });

  final String id;
  final String title;
  final Destination destination;
  final String endedTitle;
}

/// The library, or the listening history, cannot sync until the server is
/// repaired or this device is reset.
final librarySyncActivityProvider = Provider<List<ActivityItem>>(
  (ref) => [?ref.watch(_librarySyncItemProvider)],
);

/// While the library cannot sync, no earlier problem may stand as over. A sync
/// that failed in a way that another try can help has no item of its own.
final librarySyncWithdrawnIdsProvider = Provider<Set<String>>(
  (ref) => switch (ref.watch(syncLineProvider)) {
    NoSyncLine() || SyncingLine() => const {},
    SyncFailedLine() ||
    SyncRefusedLine() ||
    ServerRestoredLine() ||
    ListensRestoredLine() => {
      for (final problem in _SyncProblem.values)
        if (problem.id != ref.watch(_librarySyncItemProvider)?.id) problem.id,
    },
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
      SyncRefusedLine(:final message) => _item(_SyncProblem.refused, message),
      ServerRestoredLine(:final message) => _item(
        _SyncProblem.serverRestored,
        message,
      ),
      ListensRestoredLine(:final message) => _item(
        _SyncProblem.listensRestored,
        message,
      ),
    };
  }
}

final _librarySyncItemProvider =
    NotifierProvider<_LibrarySyncItem, ActivityItem?>(_LibrarySyncItem.new);

ActivityItem _item(_SyncProblem problem, String? detail) => ActivityItem(
  id: problem.id,
  kind: ActivityKind.librarySync,
  severity: ActivitySeverity.error,
  title: problem.title,
  detail: detail,
  destination: problem.destination,
  endedTitle: problem.endedTitle,
  isWork: false,
);
