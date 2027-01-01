import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:frontend/models/activity/activity_item.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/services/activity/activity_feed.dart';

/// What the jobs and conditions report, set by hand in place of the app's own
/// sources. The real feed stands on it: it closes banners and takes out what
/// is over. Each report is the whole list.
class ScenarioReports {
  ScenarioReports([this._first = const []]);

  /// Is there from the first frame on.
  final List<ActivityItem> _first;
  final _reports = StreamController<List<ActivityItem>>();
  late final _latest = StreamProvider<List<ActivityItem>>(
    (ref) => _reports.stream,
  );

  void put(List<ActivityItem> items) => _reports.add(items);

  Override get asOverride => activityFeedProvider.overrideWithBuild(
    (ref, _) => ref.watch(_latest).value ?? _first,
  );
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
