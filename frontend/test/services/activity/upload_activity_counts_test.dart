import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/activity/activity_item.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/services/activity/upload_activity.dart';
import 'package:frontend/services/uploads/uploads_overview.dart';

import '../../helpers/activity_fakes.dart';

/// The adapter's items for an overview with these counts and runs.
List<ActivityItem> _itemsFor({
  int needsAttention = 0,
  int readyForReview = 0,
  List<UploadRunSummary> runs = const [],
  UploadsAvailability availability = UploadsAvailability.available,
}) {
  final fakes = ActivityFakes();
  final container = fakes.container();
  container
      .read(fakes.overview.notifier)
      .set(
        UploadsOverview(
          availability: availability,
          counts: UploadCounts(
            total: needsAttention + readyForReview,
            inProgress: 0,
            readyForReview: readyForReview,
            needsAttention: needsAttention,
            done: 0,
            cancelled: 0,
            expired: 0,
          ),
          runs: runs,
        ),
      );
  return container.read(uploadActivityProvider);
}

ActivityItem _attention(String title) => ActivityItem(
  id: 'upload:attention',
  kind: ActivityKind.upload,
  severity: ActivitySeverity.error,
  title: title,
  destination: const OpenUploads(),
  endedTitle: 'No upload needs attention',
  isWork: false,
);

ActivityItem _review(String title) => ActivityItem(
  id: 'upload:review',
  kind: ActivityKind.upload,
  severity: ActivitySeverity.info,
  title: title,
  destination: const OpenUploads(),
  endedTitle: 'No upload is ready for review',
  isWork: false,
);

void _countTests() {
  group('upload items from the counts', () {
    test('uploads that need attention are an error', () {
      expect(_itemsFor(needsAttention: 1), [
        _attention('1 upload needs attention'),
      ]);
      expect(_itemsFor(needsAttention: 3), [
        _attention('3 uploads need attention'),
      ]);
    });

    test('uploads held for review are reported', () {
      expect(_itemsFor(readyForReview: 1), [
        _review('1 upload ready for review'),
      ]);
      expect(_itemsFor(readyForReview: 1200), [
        _review('1,200 uploads ready for review'),
      ]);
    });

    test('stay when no run offers Cancel, and while offline', () {
      final items = _itemsFor(
        needsAttention: 2,
        readyForReview: 2,
        runs: [uploadRun('finished', state: 'done', filesFound: 4)],
        availability: UploadsAvailability.offline,
      );
      expect(items, [
        _attention('2 uploads need attention'),
        _review('2 uploads ready for review'),
      ]);
    });

    test('follow the run items', () {
      final items = _itemsFor(
        needsAttention: 1,
        runs: [uploadRun('run', filesFound: 2, filesPrepared: 2, queued: 1)],
      );
      expect(
        [for (final item in items) item.id],
        ['upload:run', 'upload:attention'],
      );
    });
  });
}

void main() {
  _countTests();
}
