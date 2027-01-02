import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/activity/activity_item.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/conversion_job.dart';
import 'package:frontend/models/server_blocked_reason.dart';
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/services/activity/activity_feed.dart';
import 'package:frontend/services/activity/activity_registration.dart';
import 'package:frontend/services/deletion/delete_job.dart';
import 'package:frontend/services/download/download_queue.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';

import '../../helpers/activity_fakes.dart';

const _serverAccepts = 'The server accepts this app again';
const _syncFailed = "Couldn't sync your library.";
const _refusal = 'The library of this server is being repaired.';
const _adminMustAct = "The server's admin needs to fix it.";
const _otherReason = 'The music folder is read-only.';
const _mergeQuestion =
    'Another artist is now called Nonet. Renaming would merge the two.';
const _otherQuestion =
    'Another artist is now called Trio. Renaming would merge the two.';

/// A condition that [hold] starts and [end] ends, and its item meanwhile.
typedef _Case = ({
  String name,
  void Function(ActivityFakes fakes, ProviderContainer container) hold,
  void Function(ActivityFakes fakes, ProviderContainer container) end,
  ActivityItem item,
});

/// The table of conditions: how each of [kind] starts and ends. A job has
/// none.
List<_Case> _casesOf(ActivityKind kind) => switch (kind) {
  ActivityKind.upload ||
  ActivityKind.deletion ||
  ActivityKind.conversion ||
  ActivityKind.download ||
  ActivityKind.batchEdit => const [],
  ActivityKind.offline => _offlineCases,
  ActivityKind.serverBlocked => _blockedCases,
  ActivityKind.librarySync => _syncCases,
  ActivityKind.staleDownloads => _staleCases,
  ActivityKind.editsToAnswer => _answerCases,
  ActivityKind.waitingEdits => _waitingCases,
  ActivityKind.possibleDuplicates => _duplicateCases,
};

final List<_Case> _offlineCases = [
  (
    name: 'offline',
    hold: (fakes, _) => fakes.conditions
      ..downloadedTracks = 5012
      ..offline = true,
    end: (fakes, _) => fakes.conditions.offline = false,
    item: const ActivityItem(
      id: 'offline',
      kind: ActivityKind.offline,
      severity: ActivitySeverity.warning,
      title: 'Offline',
      detail: 'Only the 5,012 downloaded tracks can play',
      destination: OpenLibrary(downloadedOnly: true),
      endedTitle: 'The server can be reached again',
      isWork: false,
    ),
  ),
];

final List<_Case> _blockedCases = [
  (
    name: 'signed out',
    hold: (fakes, _) =>
        fakes.conditions.blocked = ServerBlockedReason.signedOut,
    end: (fakes, _) => fakes.conditions.blocked = ServerBlockedReason.none,
    item: const ActivityItem(
      id: 'server:blocked',
      kind: ActivityKind.serverBlocked,
      severity: ActivitySeverity.error,
      title: 'Signed out',
      detail: 'Sign in again to resume network features.',
      destination: OpenChangeServer(),
      endedTitle: _serverAccepts,
      isWork: false,
    ),
  ),
  (
    name: 'another server',
    hold: (fakes, _) =>
        fakes.conditions.blocked = ServerBlockedReason.differentServer,
    end: (fakes, _) => fakes.conditions.blocked = ServerBlockedReason.none,
    item: const ActivityItem(
      id: 'server:blocked',
      kind: ActivityKind.serverBlocked,
      severity: ActivitySeverity.error,
      title: 'Different server',
      detail:
          'This library belongs to another server. Network features are '
          'paused.',
      destination: OpenChangeServer(),
      endedTitle: _serverAccepts,
      isWork: false,
    ),
  ),
];

final List<_Case> _syncCases = [
  (
    name: 'a restored server',
    hold: (fakes, _) => fakes.conditions.sync(const ServerRestoredLine()),
    end: (fakes, _) => fakes.conditions.sync(const NoSyncLine()),
    item: const ActivityItem(
      id: 'library:restored',
      kind: ActivityKind.librarySync,
      severity: ActivitySeverity.error,
      title: _syncFailed,
      detail:
          "The server's library looks restored from an older backup. This "
          "device can't sync with it until it is reset.",
      destination: OpenSettings(),
      endedTitle: 'This device can sync again',
      isWork: false,
    ),
  ),
  (
    name: 'restored listens',
    hold: (fakes, _) => fakes.conditions.sync(const ListensRestoredLine()),
    end: (fakes, _) => fakes.conditions.sync(const NoSyncLine()),
    item: const ActivityItem(
      id: 'history:restored',
      kind: ActivityKind.librarySync,
      severity: ActivitySeverity.error,
      title: "Couldn't sync your listening history.",
      detail:
          "The server's listening history looks restored from an older "
          "backup. This device can't load new listens from it until it is "
          'reset.',
      destination: OpenSettings(),
      endedTitle: 'Your listening history syncs again',
      isWork: false,
    ),
  ),
  (
    name: 'a refused library sync',
    hold: (fakes, _) => fakes.conditions.sync(SyncRefusedLine(_refusal)),
    end: (fakes, _) => fakes.conditions.sync(const NoSyncLine()),
    item: const ActivityItem(
      id: 'library:sync',
      kind: ActivityKind.librarySync,
      severity: ActivitySeverity.error,
      title: _syncFailed,
      detail: _refusal,
      destination: OpenSyncDiagnostics(),
      endedTitle: 'The library syncs again',
      isWork: false,
    ),
  ),
];

final List<_Case> _staleCases = [
  (
    name: 'stale downloads',
    hold: (fakes, _) => fakes.conditions.staleDownloads = 2,
    end: (fakes, _) => fakes.conditions.staleDownloads = 0,
    item: const ActivityItem(
      id: 'download:stale',
      kind: ActivityKind.staleDownloads,
      severity: ActivitySeverity.info,
      title:
          '2 downloaded tracks changed on the server since you downloaded '
          'them (audio, tags, or artwork).',
      destination: OpenDownloads(),
      endedTitle: 'No changed downloads to review',
      isWork: false,
    ),
  ),
];

final List<_Case> _answerCases = [
  (
    name: 'edits to answer',
    hold: (fakes, _) => fakes.conditions.edits(conflicted: 2, rejected: 3),
    end: (fakes, _) => fakes.conditions.edits(),
    item: const ActivityItem(
      id: 'edit:unanswered',
      kind: ActivityKind.editsToAnswer,
      severity: ActivitySeverity.error,
      title: '2 edits in conflict • 3 edits rejected',
      destination: OpenEditConflict(),
      endedTitle: 'No edit needs an answer',
      isWork: false,
      count: 5,
    ),
  ),
  (
    name: 'edits that ask something',
    hold: (fakes, _) => fakes.conditions.edits(
      conflicted: 3,
      waitingFor: [_otherReason],
      asking: [_mergeQuestion, _otherQuestion],
    ),
    end: (fakes, _) => fakes.conditions.edits(),
    item: const ActivityItem(
      id: 'edit:unanswered',
      kind: ActivityKind.editsToAnswer,
      severity: ActivitySeverity.error,
      title: '3 edits in conflict',
      detail: '$_mergeQuestion\n$_otherQuestion',
      destination: OpenEditConflict(),
      endedTitle: 'No edit needs an answer',
      isWork: false,
      count: 3,
    ),
  ),
];

final List<_Case> _waitingCases = [
  (
    name: 'waiting edits',
    hold: (fakes, _) => fakes.conditions.edits(pending: 1),
    end: (fakes, _) => fakes.conditions.edits(),
    item: const ActivityItem(
      id: 'edit:waiting',
      kind: ActivityKind.waitingEdits,
      severity: ActivitySeverity.info,
      title: '1 edit pending',
      endedTitle: 'No edit is waiting',
      isWork: false,
    ),
  ),
  (
    name: 'waiting edits the server has a sentence for',
    hold: (fakes, _) => fakes.conditions.edits(
      pending: 4,
      waitingFor: [_adminMustAct, _otherReason],
    ),
    end: (fakes, _) => fakes.conditions.edits(),
    item: const ActivityItem(
      id: 'edit:waiting',
      kind: ActivityKind.waitingEdits,
      severity: ActivitySeverity.warning,
      title: '4 edits pending',
      detail: '$_adminMustAct\n$_otherReason',
      destination: OpenEditConflict(),
      endedTitle: 'No edit is waiting',
      isWork: false,
    ),
  ),
];

final List<_Case> _duplicateCases = [
  for (final (count, title) in [
    (1, '1 upload is a possible duplicate'),
    (1200, '1,200 uploads are possible duplicates'),
  ])
    (
      name: '$count possible duplicates',
      hold: (fakes, container) => container
          .read(fakes.overview.notifier)
          .set(uploadsInStates({UploadItemState.duplicateConflict: count})),
      end: (fakes, container) => container
          .read(fakes.overview.notifier)
          .set(uploadsInStates({UploadItemState.imported: count})),
      item: ActivityItem(
        id: 'upload:duplicates',
        kind: ActivityKind.possibleDuplicates,
        severity: ActivitySeverity.warning,
        title: title,
        destination: const OpenUploads(),
        endedTitle: 'No upload is a possible duplicate',
        isWork: false,
        count: count,
      ),
    ),
];

/// What all adapters together report.
List<ActivityItem> _reports(ProviderContainer container) => [
  for (final source in container.read(activitySourcesProvider))
    ...container.read(source),
];

void _conditionTests() {
  group('a condition is listed while it holds, and as over after', () {
    for (final (:name, :hold, :end, :item) in [
      for (final kind in ActivityKind.values) ..._casesOf(kind),
    ]) {
      test(name, () async {
        final fakes = ActivityFakes();
        final container = fakes.container();
        container.listen(activityFeedProvider, (_, _) {});
        expect(container.read(activityFeedProvider), isEmpty);

        hold(fakes, container);
        await container.pump();
        expect(container.read(activityFeedProvider), [item]);

        end(fakes, container);
        await container.pump();
        expect(container.read(activityFeedProvider), [
          item.flagged(cleared: true, dismissedFromBanner: false),
        ]);
      });
    }
  });
}

void _offlineDetailTests() {
  test('offline says how many tracks can play, or that it is not known', () {
    final fakes = ActivityFakes();
    final container = fakes.container();
    fakes.conditions.offline = true;
    String? detail() => _reports(container).single.detail;

    expect(detail(), 'Only downloaded tracks can play');
    for (final (count, sentence) in [
      (0, 'Nothing is downloaded, so nothing can play'),
      (1, 'Only the 1 downloaded track can play'),
      (2, 'Only the 2 downloaded tracks can play'),
    ]) {
      fakes.conditions.downloadedTracks = count;
      expect(detail(), sentence);
    }
  });
}

void _jobTests() {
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
      expect(
        {for (final item in items) item.kind},
        {
          for (final kind in ActivityKind.values)
            if (_casesOf(kind).isEmpty) kind,
        },
      );
    });
  });
}

void main() {
  _jobTests();
  _conditionTests();
  _offlineDetailTests();
}
