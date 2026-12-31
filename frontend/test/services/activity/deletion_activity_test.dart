import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/activity/activity_item.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/services/activity/activity_feed.dart';
import 'package:frontend/services/deletion/delete_job.dart';
import 'package:frontend/services/deletion/deletion_activity.dart';

import '../../helpers/activity_fakes.dart';

/// The adapter's items for [jobs].
List<ActivityItem> _itemsFor(List<DeleteJob> jobs) {
  final fakes = ActivityFakes();
  final container = fakes.container();
  fakes.deletions.put(jobs);
  return container.read(deletionActivityProvider);
}

void _itemTests() {
  group('deletion items', () {
    test('words and grades each phase; a completed job has no item', () {
      const expected = {
        DeleteJobPhase.accepted: (ActivitySeverity.info, 'Deleting 3 tracks'),
        DeleteJobPhase.running: (ActivitySeverity.info, 'Deleting 3 tracks'),
        DeleteJobPhase.unconfirmed: (
          ActivitySeverity.warning,
          'Checking on a deletion of 3 tracks',
        ),
        DeleteJobPhase.unknown: (
          ActivitySeverity.warning,
          'Result unknown for a deletion of 3 tracks',
        ),
        DeleteJobPhase.partial: (
          ActivitySeverity.warning,
          'Some of 3 tracks were not deleted',
        ),
        DeleteJobPhase.rejected: (
          ActivitySeverity.error,
          'Could not delete 3 tracks',
        ),
        DeleteJobPhase.failed: (
          ActivitySeverity.error,
          'Could not delete 3 tracks',
        ),
      };
      const outcomes = {
        DeleteJobPhase.unknown,
        DeleteJobPhase.partial,
        DeleteJobPhase.rejected,
        DeleteJobPhase.failed,
      };
      for (final MapEntry(key: phase, value: (severity, title))
          in expected.entries) {
        expect(_itemsFor([deleteJob('op', phase, targets: 3)]), [
          ActivityItem(
            id: 'deletion:op',
            kind: ActivityKind.deletion,
            severity: severity,
            title: title,
            destination: const OpenDeletionJobs(),
            endedTitle: 'Deleted 3 tracks',
            isWork: true,
            isOutcome: outcomes.contains(phase),
          ),
        ], reason: phase.name);
      }
      expect(_itemsFor([deleteJob('op', DeleteJobPhase.completed)]), isEmpty);
    });

    test('counts its targets, else its items, else says tracks', () {
      final items = _itemsFor([
        deleteJob('one', DeleteJobPhase.accepted),
        deleteJob(
          'listed',
          DeleteJobPhase.running,
          targets: 0,
          items: [DeleteItemStatus.pending, DeleteItemStatus.pending],
        ),
        deleteJob('bare', DeleteJobPhase.accepted, targets: 0),
      ]);
      expect(
        [for (final item in items) item.title],
        ['Deleting 1 track', 'Deleting 2 tracks', 'Deleting tracks'],
      );
    });
  });
}

void _notSentTests() {
  group('a deletion that is not sent yet', () {
    test('is not told as being deleted', () {
      final items = _itemsFor([
        deleteJob('three', DeleteJobPhase.submitting, targets: 3),
        deleteJob('bare', DeleteJobPhase.submitting, targets: 0),
      ]);
      expect(
        [for (final item in items) (item.severity, item.title)],
        [
          (ActivitySeverity.info, 'Deletion of 3 tracks waits for the server'),
          (ActivitySeverity.info, 'Deletion of tracks waits for the server'),
        ],
      );
    });
  });
}

void _progressTests() {
  group('deletion progress', () {
    test('is the share of finished items', () {
      final item = _itemsFor([
        deleteJob(
          'op',
          DeleteJobPhase.running,
          targets: 8,
          items: [
            DeleteItemStatus.deleted,
            DeleteItemStatus.alreadyDeleted,
            DeleteItemStatus.conflict,
            DeleteItemStatus.busy,
            DeleteItemStatus.failed,
            DeleteItemStatus.running,
            DeleteItemStatus.pending,
            DeleteItemStatus.unrecognized,
          ],
        ),
      ]).single;
      expect(item.progress, 5 / 8);
    });

    test('is null, never 0, without items or outside the running phases', () {
      for (final job in [
        deleteJob('op', DeleteJobPhase.submitting, targets: 2),
        deleteJob('op', DeleteJobPhase.accepted, targets: 2),
        deleteJob('op', DeleteJobPhase.running, targets: 2),
        deleteJob(
          'op',
          DeleteJobPhase.failed,
          items: [DeleteItemStatus.failed],
        ),
      ]) {
        expect(_itemsFor([job]).single.progress, isNull, reason: '$job');
      }
    });

    test('follows the manager', () {
      final fakes = ActivityFakes();
      final container = fakes.container();
      container.listen(deletionActivityProvider, (_, _) {});
      expect(container.read(deletionActivityProvider), isEmpty);
      for (final (status, progress) in [
        (DeleteItemStatus.pending, 0.0),
        (DeleteItemStatus.deleted, 0.5),
      ]) {
        fakes.deletions.put([
          deleteJob(
            'op',
            DeleteJobPhase.running,
            targets: 2,
            items: [status, DeleteItemStatus.pending],
          ),
        ]);
        expect(
          container.read(deletionActivityProvider).single.progress,
          progress,
        );
      }
    });
  });
}

void _endedTests() {
  test('a deletion that completed says how many tracks it deleted', () async {
    final fakes = ActivityFakes();
    final container = fakes.container()
      ..listen(activityFeedProvider, (_, _) {});
    fakes.deletions.put([
      deleteJob('many', DeleteJobPhase.running, targets: 1200),
      deleteJob('one', DeleteJobPhase.unconfirmed),
      deleteJob('bare', DeleteJobPhase.accepted, targets: 0),
    ]);
    await container.pump();
    fakes.deletions.put([
      for (final op in ['many', 'one', 'bare'])
        deleteJob(op, DeleteJobPhase.completed),
    ]);
    await container.pump();
    expect(
      [for (final item in container.read(activityFeedProvider)) item.title],
      ['Deleted 1,200 tracks', 'Deleted 1 track', 'Deleted tracks'],
    );
  });
}

void _closedBannerTests() {
  test('closing the notice that a deletion is checked on hides that one: what '
      'came of the deletion has a banner of its own', () async {
    for (final (outcome, title) in [
      (DeleteJobPhase.partial, 'Some of 3 tracks were not deleted'),
      (DeleteJobPhase.unknown, 'Result unknown for a deletion of 3 tracks'),
    ]) {
      final fakes = ActivityFakes();
      final container = fakes.container()
        ..listen(activityFeedProvider, (_, _) {});
      Future<String?> bannerAt(DeleteJobPhase phase) async {
        fakes.deletions.put([deleteJob('op', phase, targets: 3)]);
        await container.pump();
        final item = container.read(activityFeedProvider).single;
        return item.dismissedFromBanner ? null : item.title;
      }

      void close() => container
          .read(activityFeedCommandsProvider)
          .dismissFromBanner('deletion:op');

      expect(
        await bannerAt(DeleteJobPhase.unconfirmed),
        'Checking on a deletion of 3 tracks',
      );
      close();
      expect(await bannerAt(DeleteJobPhase.unconfirmed), isNull);
      expect(await bannerAt(outcome), title);
      close();
      expect(await bannerAt(outcome), isNull);
    }
  });
}

void main() {
  _closedBannerTests();
  _endedTests();
  _itemTests();
  _notSentTests();
  _progressTests();
}
