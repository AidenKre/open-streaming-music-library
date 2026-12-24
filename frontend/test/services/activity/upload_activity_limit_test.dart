import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/activity/activity_item.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:frontend/services/uploads/uploads_overview.dart';

import '../../helpers/activity_fakes.dart';

extension on FakedActivityFeed {
  Future<List<ActivityItem>> withRuns(
    List<UploadRunSummary> runs, {
    bool paused = false,
  }) {
    uploads = uploadsOverview(runs, transfersPaused: paused);
    return items();
  }
}

/// 5,000 files found, of which 2,500 were prepared and 2,000 accepted.
UploadRunSummary _stopped({
  String runId = 'run',
  int queued = 500,
  int notSentLimit = 3000,
}) => uploadRun(
  runId,
  label: 'Jazz',
  state: UploadRunState.stoppedAtLimit,
  filesFound: 5000,
  filesPrepared: 2500,
  notSentLimit: notSentLimit,
  queued: queued,
  imported: 2000 - queued,
);

UploadRunSummary _sending(String runId) => uploadRun(
  runId,
  label: 'Jazz',
  filesFound: 5000,
  filesPrepared: 2500,
  queued: 500,
);

ActivityItem _stoppedItem({
  String title = 'Uploading Jazz',
  String files = '3,000 files',
  double? progress,
  bool bannerClosed = false,
}) => ActivityItem(
  id: 'upload:run',
  kind: ActivityKind.upload,
  severity: ActivitySeverity.warning,
  title: title,
  detail: 'Not uploaded, over your storage limit: $files',
  destination: const OpenUploads(),
  endedTitle: 'Upload of Jazz ended',
  isWork: true,
  progress: progress,
  dismissedFromBanner: bannerClosed,
);

void _stoppedTests() {
  test('an upload stopped at the storage limit goes on with the files the '
      'server took, names the others, and shows its closed banner '
      'again', () async {
    final feed = FakedActivityFeed();
    await feed.withRuns([_sending('run')]);
    feed.closeBanner('upload:run');

    expect(await feed.withRuns([_stopped()]), [_stoppedItem(progress: 0.75)]);
    expect(await feed.withRuns([_stopped()], paused: true), [
      _stoppedItem(title: 'Upload paused: Jazz', progress: 0.75),
    ]);
  });

  test('once the files the server took are sent, it still names the '
      'others', () async {
    final feed = FakedActivityFeed();
    await feed.withRuns([_stopped(queued: 1)]);
    feed.closeBanner('upload:run');

    expect(await feed.withRuns([_stopped(queued: 0)], paused: true), [
      _stoppedItem(title: 'Upload of Jazz ended', bannerClosed: true),
    ]);
    expect(await feed.withRuns([_stopped(queued: 0, notSentLimit: 1)]), [
      _stoppedItem(
        title: 'Upload of Jazz ended',
        files: '1 file',
        bannerClosed: true,
      ),
    ]);
  });
}

void _refusedFileTests() {
  test('a run that goes on after one file was refused at the storage limit '
      'counts all its other files, and names the refused one once it is '
      'sending', () async {
    final feed = FakedActivityFeed();
    Future<(String, ActivitySeverity, String?, double?)> itemOf(
      String state, {
      required int prepared,
      required int imported,
    }) async {
      final item = (await feed.withRuns([
        uploadRun(
          'run',
          label: 'Jazz',
          state: state,
          filesFound: 11,
          filesPrepared: prepared,
          notSentLimit: 1,
          queued: 3,
          imported: imported,
        ),
      ])).single;
      return (item.title, item.severity, item.detail, item.progress);
    }

    expect(await itemOf(UploadRunState.preparing, prepared: 6, imported: 2), (
      'Uploading Jazz',
      ActivitySeverity.info,
      null,
      0.2,
    ));
    expect(await itemOf(UploadRunState.needsFolder, prepared: 6, imported: 2), (
      'Choose the folder again for Jazz',
      ActivitySeverity.warning,
      null,
      0.2,
    ));
    expect(await itemOf(UploadRunState.sending, prepared: 11, imported: 7), (
      'Uploading Jazz',
      ActivitySeverity.warning,
      'Not uploaded, over your storage limit: 1 file',
      0.7,
    ));
  });
}

void _removedTests() {
  test('a stopped upload leaves with its run, whether its banner was closed or '
      'not, and any other stays as over', () async {
    final feed = FakedActivityFeed();
    final standing = await feed.withRuns([
      _stopped(runId: 'closed'),
      _stopped(runId: 'open'),
      _sending('other'),
    ]);
    expect(
      [for (final item in standing) item.id],
      ['upload:closed', 'upload:open', 'upload:other'],
    );
    feed.closeBanner('upload:closed');

    for (final runs in [
      <UploadRunSummary>[],
      [_sending('later')],
    ]) {
      final items = await feed.withRuns(runs);
      expect(
        [
          for (final item in items)
            if (item.cleared) item.id,
        ],
        ['upload:other'],
      );
      expect(items, hasLength(1 + runs.length));
    }
  });
}

void main() {
  _stoppedTests();
  _refusedFileTests();
  _removedTests();
}
