import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/activity/activity_item.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/services/activity/upload_activity.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:frontend/services/uploads/uploads_overview.dart';

import '../../helpers/activity_fakes.dart';

/// The adapter's items for [overview].
List<ActivityItem> _itemsFor(UploadsOverview? overview) {
  final fakes = ActivityFakes();
  final container = fakes.container();
  container.read(fakes.overview.notifier).set(overview);
  return container.read(uploadActivityProvider);
}

ActivityItem _single(UploadRunSummary run) =>
    _itemsFor(uploadsOverview([run])).single;

void _itemTests() {
  group('upload items', () {
    test('one per run that offers Cancel, with progress by files', () {
      final items = _itemsFor(
        uploadsOverview([
          uploadRun(
            'run',
            label: 'Jazz',
            filesFound: 10,
            filesPrepared: 10,
            queued: 4,
            imported: 6,
          ),
          uploadRun('finished', state: UploadRunState.done, filesFound: 2),
          uploadRun('gone', state: UploadRunState.cancelled, filesFound: 2),
        ]),
      );
      expect(items, const [
        ActivityItem(
          id: 'upload:run',
          kind: ActivityKind.upload,
          severity: ActivitySeverity.info,
          title: 'Uploading Jazz',
          destination: OpenUploads(),
          endedTitle: 'Upload of Jazz ended',
          isWork: true,
          progress: 0.6,
        ),
      ]);
    });

    test('a run waiting for its folder is a warning', () {
      final item = _single(
        uploadRun('run', label: 'Jazz', state: UploadRunState.needsFolder),
      );
      expect(item.severity, ActivitySeverity.warning);
      expect(item.title, 'Choose the folder again for Jazz');
    });

    test('says paused while nothing can be sent', () {
      final run = uploadRun(
        'run',
        label: 'Jazz',
        state: UploadRunState.preparing,
      );
      for (final overview in [
        uploadsOverview([run], availability: UploadsAvailability.offline),
        uploadsOverview([run], transfersPaused: true),
      ]) {
        final item = _itemsFor(overview).single;
        expect(item.title, 'Upload paused: Jazz');
        expect(item.severity, ActivitySeverity.info);
      }
    });
  });
}

void _progressTests() {
  group('upload progress', () {
    test('is null, never 0, while the files found are unknown or none', () {
      for (final found in [null, 0]) {
        final item = _single(
          uploadRun('run', state: UploadRunState.preparing, filesFound: found),
        );
        expect(item.progress, isNull, reason: 'filesFound: $found');
      }
    });

    test('follows the overview', () {
      final fakes = ActivityFakes();
      final container = fakes.container();
      container.listen(uploadActivityProvider, (_, _) {});
      expect(container.read(uploadActivityProvider), isEmpty);
      for (final (queued, progress) in [(8, 0.2), (1, 0.9)]) {
        container
            .read(fakes.overview.notifier)
            .set(
              uploadsOverview([
                uploadRun(
                  'run',
                  filesFound: 10,
                  filesPrepared: 10,
                  queued: queued,
                  imported: 10 - queued,
                ),
              ]),
            );
        expect(
          container.read(uploadActivityProvider).single.progress,
          progress,
        );
      }
    });
  });
}

void _countingTests() {
  group('upload items before the files are counted', () {
    test('an upload that is sending its prepared files has not ended', () {
      final item = _single(
        uploadRun(
          'run',
          label: 'Selected files',
          filesFound: 3,
          filesPrepared: 3,
        ),
      );
      expect(item.title, 'Uploading Selected files');
    });
  });
}

void main() {
  _itemTests();
  _progressTests();
  _countingTests();
}
