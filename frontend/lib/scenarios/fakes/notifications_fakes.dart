import 'package:frontend/models/activity/activity_item.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/services/activity/activity_feed.dart';

/// An activity feed that holds the items it is given, in memory.
class ScenarioActivityFeed extends ActivityFeed {
  ScenarioActivityFeed([this._first = const []]);

  final List<ActivityItem> _first;

  @override
  List<ActivityItem> build() => _first;

  void put(List<ActivityItem> items) => state = items;

  @override
  void dismissFromBanner(String id) => state = [
    for (final item in state)
      item.id == id
          ? item.flagged(cleared: false, dismissedFromBanner: true)
          : item,
  ];

  @override
  void removeEnded(Iterable<String> ids) {
    final asked = ids.toSet();
    state = [
      for (final item in state)
        if (!item.cleared || !asked.contains(item.id)) item,
    ];
  }
}

const scenarioOffline = ActivityItem(
  id: 'offline',
  kind: ActivityKind.offline,
  severity: ActivitySeverity.warning,
  title: 'Offline',
  detail: 'Only the 70 downloaded tracks can play',
  destination: OpenLibrary(downloadedOnly: true),
  endedTitle: 'The server can be reached again',
  isWork: false,
);

const scenarioConflicts = ActivityItem(
  id: 'edit:unanswered',
  kind: ActivityKind.editsToAnswer,
  severity: ActivitySeverity.error,
  title: '2 edits in conflict',
  detail: 'The server changed tracks you edited',
  destination: OpenEditConflict(),
  endedTitle: 'No edit needs an answer',
  isWork: false,
);

const scenarioChanged = ActivityItem(
  id: 'download:stale',
  kind: ActivityKind.staleDownloads,
  severity: ActivitySeverity.info,
  title: '3 downloads changed on the server',
  destination: OpenDownloads(),
  endedTitle: 'No changed downloads to review',
  isWork: false,
);

/// Edits that only wait, which lead nowhere.
const scenarioWaiting = ActivityItem(
  id: 'edit:waiting',
  kind: ActivityKind.waitingEdits,
  severity: ActivitySeverity.info,
  title: '1 edit pending',
  endedTitle: 'No edit is waiting',
  isWork: false,
);

const scenarioUpload = ActivityItem(
  id: 'upload:1',
  kind: ActivityKind.upload,
  severity: ActivitySeverity.info,
  title: 'Uploading Night Glass',
  progress: 0.4,
  destination: OpenUploads(),
  endedTitle: 'Upload of Night Glass ended',
  isWork: true,
);
