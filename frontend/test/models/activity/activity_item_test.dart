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
  title: 'Uploading',
  destination: const OpenDeletionJobs(),
  progress: progress,
  cleared: cleared,
  dismissedFromBanner: dismissedFromBanner,
);

void main() {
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
