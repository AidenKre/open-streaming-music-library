import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/activity/activity_item.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/conversion_job.dart';
import 'package:frontend/services/activity/activity_feed.dart';
import 'package:frontend/services/deletion/delete_job.dart';
import 'package:frontend/services/download/download_queue.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';

import '../../helpers/activity_fakes.dart';

void _registrationTests() {
  group('registered adapters', () {
    test('each job feeds the list, its item with its destination', () async {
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
    });
  });
}

void main() {
  _registrationTests();
}
