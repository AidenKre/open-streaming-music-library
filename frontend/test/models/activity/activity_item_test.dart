import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/activity/activity_item.dart';
import 'package:frontend/models/app/destination.dart';

ActivityItem _item({
  double? progress,
  bool cleared = false,
  bool dismissedFromBanner = false,
}) => ActivityItem(
  id: 'upload:1',
  kind: ActivityKind.upload,
  severity: ActivitySeverity.warning,
  title: cleared ? 'Upload ended' : 'Uploading',
  endedTitle: 'Upload ended',
  isWork: true,
  destination: cleared ? null : const OpenDeletionJobs(),
  progress: progress,
  cleared: cleared,
  dismissedFromBanner: dismissedFromBanner,
);

void _endedTests() {
  const running = ActivityItem(
    id: 'offline',
    kind: ActivityKind.offline,
    severity: ActivitySeverity.warning,
    title: 'Offline',
    detail: 'Nothing can play',
    destination: OpenDownloads(),
    endedTitle: 'Online again',
    isWork: true,
    progress: 0.5,
  );

  test('an item that is over has its ended title, without detail, destination '
      'and progress, however often it is flagged', () {
    const ended = ActivityItem(
      id: 'offline',
      kind: ActivityKind.offline,
      severity: ActivitySeverity.warning,
      title: 'Online again',
      endedTitle: 'Online again',
      isWork: true,
      cleared: true,
    );
    final once = running.flagged(cleared: true, dismissedFromBanner: false);
    expect(once, ended);
    expect(once.flagged(cleared: true, dismissedFromBanner: false), ended);
  });

  test('an item that is not over keeps all of them, and items that differ in '
      'one are not equal', () {
    ActivityItem item({
      String? detail = 'Nothing can play',
      String endedTitle = 'Online again',
      bool isWork = true,
      Destination? destination = const OpenDownloads(),
    }) => ActivityItem(
      id: 'offline',
      kind: ActivityKind.offline,
      severity: ActivitySeverity.warning,
      title: 'Offline',
      detail: detail,
      destination: destination,
      endedTitle: endedTitle,
      isWork: isWork,
      progress: 0.5,
    );
    final kept = running.flagged(cleared: false, dismissedFromBanner: false);
    expect(kept, item());
    expect(kept, isNot(item(detail: null)));
    expect(kept, isNot(item(endedTitle: 'Back online')));
    expect(kept, isNot(item(isWork: false)));
    expect(kept, isNot(item(destination: null)));
  });
}

void main() {
  _endedTests();

  test('flagged sets the two flags and keeps every other field', () {
    expect(
      _item(progress: 0.5).flagged(cleared: false, dismissedFromBanner: true),
      _item(progress: 0.5, dismissedFromBanner: true),
    );
  });

  test('flagged as cleared has no progress', () {
    expect(
      _item(progress: 0.5).flagged(cleared: true, dismissedFromBanner: false),
      _item(cleared: true),
    );
  });
}
