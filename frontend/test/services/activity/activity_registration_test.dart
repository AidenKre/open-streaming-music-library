import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/activity/activity_item.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/conversion_job.dart';
import 'package:frontend/models/server_blocked_reason.dart';
import 'package:frontend/services/activity/activity_feed.dart';
import 'package:frontend/services/deletion/delete_job.dart';
import 'package:frontend/services/download/download_queue.dart';
import 'package:frontend/services/library_sync_status.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';

import '../../helpers/activity_fakes.dart';

/// How the condition of [kind] starts and ends, and the title of its item
/// then; null for a job.
({
  void Function(ActivityFakes fakes, ProviderContainer container) hold,
  void Function(ActivityFakes fakes, ProviderContainer container) end,
  String endedTitle,
})?
_condition(ActivityKind kind) => switch (kind) {
  ActivityKind.upload ||
  ActivityKind.deletion ||
  ActivityKind.conversion ||
  ActivityKind.download ||
  ActivityKind.batchEdit => null,
  ActivityKind.offline => (
    hold: (fakes, _) => fakes.conditions.offline = true,
    end: (fakes, _) => fakes.conditions.offline = false,
    endedTitle: 'The server can be reached again',
  ),
  ActivityKind.serverBlocked => (
    hold: (fakes, _) =>
        fakes.conditions.blocked = ServerBlockedReason.signedOut,
    end: (fakes, _) => fakes.conditions.blocked = ServerBlockedReason.none,
    endedTitle: 'The server accepts this app again',
  ),
  ActivityKind.librarySync => (
    hold: (fakes, _) => fakes.conditions.sync(LibrarySyncStatus.serverRestored),
    end: (fakes, _) => fakes.conditions.sync(LibrarySyncStatus.idle),
    endedTitle: 'This device can sync again',
  ),
  ActivityKind.staleDownloads => (
    hold: (fakes, _) => fakes.conditions.staleDownloads = 1,
    end: (fakes, _) => fakes.conditions.staleDownloads = 0,
    endedTitle: 'No changed downloads to review',
  ),
  ActivityKind.editsToAnswer => (
    hold: (fakes, _) => fakes.conditions.edits(rejected: 1),
    end: (fakes, _) => fakes.conditions.edits(),
    endedTitle: 'No edit needs an answer',
  ),
  ActivityKind.waitingEdits => (
    hold: (fakes, _) => fakes.conditions.edits(pending: 1),
    end: (fakes, _) => fakes.conditions.edits(),
    endedTitle: 'No edit is waiting',
  ),
  ActivityKind.possibleDuplicates => (
    hold: (fakes, container) => container
        .read(fakes.overview.notifier)
        .set(uploadsInStates({ServerItemState.duplicateConflict: 1})),
    end: (fakes, container) =>
        container.read(fakes.overview.notifier).set(uploadsInStates({})),
    endedTitle: 'No upload is a possible duplicate',
  ),
};

void _conditionTests() {
  test('every kind of condition feeds the list, and stands there under a '
      'title of its own once it is over', () async {
    for (final kind in ActivityKind.values) {
      final condition = _condition(kind);
      if (condition == null) continue;
      final fakes = ActivityFakes();
      final container = fakes.container();
      container.listen(activityFeedProvider, (_, _) {});

      condition.hold(fakes, container);
      await container.pump();
      final item = container.read(activityFeedProvider).single;
      expect(item.kind, kind);
      expect(item.cleared, isFalse);

      condition.end(fakes, container);
      await container.pump();
      final ended = container.read(activityFeedProvider).single;
      expect(ended.id, item.id);
      expect(ended.cleared, isTrue);
      expect(ended.title, condition.endedTitle);
    }
  });
}

void _registrationTests() {
  group('registered adapters', () {
    test('every kind feeds the list, each item with its destination', () async {
      final fakes = ActivityFakes();
      final container = fakes.container();
      container.listen(activityFeedProvider, (_, _) {});
      expect(container.read(activityFeedProvider), isEmpty);

      container
          .read(fakes.overview.notifier)
          .set(
            uploadsOverview([
              uploadRun('run', state: UploadRunState.preparing),
            ]),
          );
      fakes.deletions.put([deleteJob('op', DeleteJobPhase.submitting)]);
      fakes.conversions.put([conversionJob(1, const ConversionRunning())]);
      fakes.downloads.put([downloadJob('a', const Queued())]);
      fakes.sentBatches = [sentBatch('id', artist: 'The Band')];
      await container.pump();

      final items = container.read(activityFeedProvider);
      expect(
        {for (final item in items) item.id: item.destination},
        {
          'upload:run': const OpenUploads(),
          'deletion:op': const OpenDeletionJobs(),
          'conversion:active': const OpenConversions(),
          'download:active': const OpenDownloads(),
          'batch-edit:id': null,
        },
      );
      expect(
        {for (final item in items) item.id: item.kind},
        {
          'upload:run': ActivityKind.upload,
          'deletion:op': ActivityKind.deletion,
          'conversion:active': ActivityKind.conversion,
          'download:active': ActivityKind.download,
          'batch-edit:id': ActivityKind.batchEdit,
        },
      );
      expect({
        for (final item in items) item.kind,
      }, ActivityKind.values.where((kind) => _condition(kind) == null).toSet());
    });
  });
}

void main() {
  _conditionTests();
  _registrationTests();
}
