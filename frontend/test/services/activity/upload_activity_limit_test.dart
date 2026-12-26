import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/activity/activity_item.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:frontend/services/uploads/uploads_overview.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/activity_fakes.dart';
import '../../helpers/run_async_until.dart' show turnsUntil;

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
  int count = 3000,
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
  count: count,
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
        count: 1,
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

void _progressTests() {
  test('the progress stays at 0 while the server still counts a file as '
      'queued that was refused at the storage limit', () async {
    Future<double?> progressWith({required int serverNeeds}) async {
      final feed = FakedActivityFeed();
      final items = await feed.withRuns([
        uploadRun(
          'run',
          filesFound: 3,
          filesPrepared: 3,
          notSentLimit: 1,
          queued: 2,
          serverNeeds: serverNeeds,
        ),
      ]);
      return items.single.progress;
    }

    expect(await progressWith(serverNeeds: 3), 0);
    expect(await progressWith(serverNeeds: 1), 0.5);
  });
}

void _restartTests() {
  test('after a restart an ended upload whose notice was closed is not told '
      'again, whether it was closed before or after the end; any other '
      'is', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final ended = [
      for (final id in ['at-end', 'while-sending', 'before-limit', 'open'])
        _stopped(runId: id, queued: 0),
    ];

    final before = FakedActivityFeed();
    await before.withRuns([
      _stopped(runId: 'at-end', queued: 0),
      _stopped(runId: 'while-sending'),
      _sending('before-limit'),
      _stopped(runId: 'open', queued: 0),
    ]);
    await before.itemsWhere((items) => items.length == 4);
    // Two at once, as one press closes all that wait behind the first.
    before
      ..closeBanner('upload:before-limit')
      ..closeBanner('upload:at-end')
      ..closeBanner('upload:while-sending');
    await turnsUntil(
      () => prefs.getKeys().isNotEmpty,
      reason: 'the closed notices are kept',
    );
    expect(
      [
        for (final item in await before.withRuns(ended))
          if (!item.dismissedFromBanner) item.id,
      ],
      ['upload:before-limit', 'upload:open'],
    );

    final after = FakedActivityFeed();
    await after.withRuns(ended);
    final items = await after.itemsWhere(
      (items) => items.any((item) => item.id == 'upload:open'),
    );
    expect(
      [for (final item in items) (item.id, item.dismissedFromBanner)],
      [('upload:before-limit', false), ('upload:open', false)],
    );
  });
}

void _moreRefusedTests() {
  test('a notice closed at 1 refused file is back once 3,000 are, and told '
      'after a restart until it is closed at that number', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    Future<bool?> isClosed(FakedActivityFeed feed, int refused) async {
      final items = await feed.withRuns([
        _stopped(queued: 0, notSentLimit: refused),
        _sending('other'),
      ]);
      return items
          .where((item) => item.id == 'upload:run')
          .firstOrNull
          ?.dismissedFromBanner;
    }

    /// Closes the banner and waits until that is kept.
    Future<void> close(FakedActivityFeed feed, int keptBefore) async {
      feed.closeBanner('upload:run');
      int kept() => [
        for (final key in prefs.getKeys()) ...?prefs.getStringList(key),
      ].length;
      await turnsUntil(
        () => kept() > keptBefore,
        reason: 'the closed notice is kept',
      );
    }

    final first = FakedActivityFeed();
    await first.withRuns([
      uploadRun(
        'run',
        label: 'Jazz',
        filesFound: 9,
        notSentLimit: 1,
        queued: 2,
      ),
    ]);
    await close(first, 0);
    expect(await isClosed(first, 1), isTrue);
    expect(await isClosed(first, 3000), isFalse);

    final second = FakedActivityFeed();
    await isClosed(second, 3000);
    await second.itemsWhere((items) => items.any((i) => i.id == 'upload:run'));
    expect(await isClosed(second, 3000), isFalse);
    await close(second, 1);
    expect(await isClosed(second, 3000), isTrue);

    final third = FakedActivityFeed();
    await isClosed(third, 3001);
    await third.itemsWhere((items) => items.any((i) => i.id == 'upload:run'));
    final fourth = FakedActivityFeed();
    await fourth.withRuns([
      _stopped(queued: 0),
      _stopped(runId: 'open', queued: 0),
    ]);
    final told = await fourth.itemsWhere(
      (items) => items.any((item) => item.id == 'upload:open'),
    );
    expect([for (final item in told) item.id], ['upload:open']);
  });
}

void main() {
  _stoppedTests();
  _refusedFileTests();
  _removedTests();
  _progressTests();
  _restartTests();
  _moreRefusedTests();
}
