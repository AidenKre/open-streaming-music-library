import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:frontend/models/credential_storage_status.dart';
import 'package:frontend/models/history_event.dart';
import 'package:frontend/models/upload_group.dart';
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/services/history/history_diagnostics.dart';
import 'package:frontend/services/uploads/upload_diagnostics.dart';

import '../../../helpers/test_zones.dart';
import '../sync_storage_harness.dart';

/// What the page says of the history sync, the sign-in, the uploads and the
/// clean-up.
void main() {
  _unknownTests();
  _historyTests();
  _conflictTests();
  _signInTests();
  _uploadTests();
  _cleanupTests();
}

const _listeningTime =
    'Listening time is saved as you play. If the app is closed unexpectedly, '
    'about the last 5 seconds of playback may not be counted (more if the '
    'system suspended the app).';

void _unknownTests() {
  test('a part that is not known yet has its title only, and says nothing '
      'of a zero', () async {
    final page = await SyncStorageHarness.open();
    expect([for (final part in page.state.parts) part.part], SyncPart.values);
    for (final part in const [
      SyncPart.history,
      SyncPart.uploads,
      SyncPart.cleanup,
    ]) {
      expect(page.part(part), SyncPartState(part));
    }
  });
}

void _historyTests() {
  test('the history sync that is up to date has its counts, the word on the '
      'listening time and Retry', () async {
    final page = await SyncStorageHarness.open();
    page.history = const HistoryDiagnostics();
    final part = page.part(.history);
    expect(part.summary, ['Up to date']);
    expect(
      part.details,
      SyncPartDetails(
        lines: [
          LabelledFacts('Waiting to upload', const ['0']),
          LabelledFacts('Held back', const ['0']),
        ],
        explanations: const [_listeningTime],
        offersRetry: true,
      ),
    );
  });

  test('Retry of the history sync says why it is off while the device is '
      'offline', () async {
    final page = await SyncStorageHarness.open(offline: true);
    page.history = const HistoryDiagnostics();
    expect(
      page.part(.history).details?.retryOffReason,
      'Unavailable while offline',
    );
    page.goOnline();
    await page.container.pump();
    expect(page.part(.history).details?.retryOffReason, isNull);
  });

  test('every problem of the history sync is told in a sentence, never as the '
      'raw error', () async {
    final page = await SyncStorageHarness.open();
    page.history = const HistoryDiagnostics(
      pending: 1203,
      quarantined: 2,
      frozenListens: 4,
      lastError: 'ApiException(500): {"detail":"boom"}',
      listenError: 'Bad state: disk full',
      waitingForServerSupport: true,
      serverRegressed: true,
    );
    final part = page.part(.history);
    expect(part.summary, ['Server history looks restored']);
    final details = part.details!;
    expect(details.lines.map(textOf), [
      'Waiting to upload: 1,203',
      'Held back: 2',
      'Listens waiting to be saved: 4',
    ]);
    expect(details.failures, [
      'Last sync failed',
      'A listen could not be saved',
    ]);
    expect(details.explanations, [
      _listeningTime,
      'Waiting for server history support',
      'This server does not sync listening history yet. This device keeps '
          'every event and uploads them once the server supports history sync.',
      "The server's history looks restored from an older backup. To recover, "
          'reset this device with Settings → Disconnect and sign in again; '
          "history this device hasn't uploaded yet may be lost.",
      'Restore detection is best effort: writes from other clients can raise '
          'the server revision past this device’s cursor and hide a restored '
          'backup.',
    ]);
  });
}

HistoryEventPayload _event(
  String uuid, {
  required int occurredAt,
  String type = 'track',
  String track = 'track-abc',
  double? secondsPlayed,
  double? trackLength,
}) => HistoryEventPayload(
  eventUuid: uuid,
  kind: 'play',
  entityType: type,
  entityRef: track,
  occurredAt: occurredAt,
  secondsPlayed: secondsPlayed,
  trackLength: trackLength,
);

void _conflictTests() {
  test('a conflict has both copies with the name of the track, the time on '
      "this device's 12-hour clock and the lengths, a whole number of seconds "
      'without a point', () async {
    final page = await SyncStorageHarness.open();
    page.history = HistoryDiagnostics(
      conflicts: [
        (
          local: _event(
            'mine',
            occurredAt: utcMs(2026, 12, 4, 2, 4),
            secondsPlayed: 30.5,
          ),
          server: HistoryServerEvent(
            payload: _event(
              'mine',
              occurredAt: utcMs(2026, 12, 3, 8, 30),
              type: 'future-type',
              track: 'track-xyz',
              trackLength: 100,
            ),
            revision: 5,
            receivedAt: 7,
          ),
        ),
      ],
      trackNames: const {'track-abc': 'Ember — Ann'},
    );
    expect(page.part(.history).summary, ['1 conflict needs your choice']);
    expect(page.part(.history).details!.conflicts, [
      ConflictState(
        eventUuid: 'mine',
        onThisDevice: EventCopy(
          event: const ['play', 'track', 'Ember — Ann'],
          occurredAt: '3 Dec 2026, 6:04 PM',
          lengths: const ['30.5 s played', 'track length: unknown'],
        ),
        onServer: EventCopy(
          event: const ['play', 'future-type', 'Unknown track'],
          occurredAt: '3 Dec 2026, 12:30 AM',
          lengths: const ['unknown time played', 'track length: 100 s'],
        ),
      ),
    ]);
  });
}

void _signInTests() {
  test('the sign-in follows the store, and says why it is in a file', () async {
    final page = await SyncStorageHarness.open();
    List<Object?> shown() {
      final SyncPartState(:summary, :details) = page.part(.signIn);
      return [...summary, details?.lines.map(textOf).toList()];
    }

    expect(shown(), [
      'Sign-in is stored in secure storage.',
      ['Stored in: Secure storage'],
    ]);

    page.signIn.value = const CredentialStorageStatus(
      CredentialStorageKind.fallbackFile,
      reason: 'error -34018',
    );
    expect(shown(), [
      'Sign-in is stored in an owner-only file because secure storage is '
          'unavailable (error -34018).',
      ['Stored in: An owner-only file', 'Reason: error -34018'],
    ]);

    page.signIn.value = const CredentialStorageStatus(
      CredentialStorageKind.fallbackFile,
    );
    expect(shown().last, ['Stored in: An owner-only file']);

    page.signIn.value = const CredentialStorageStatus(
      CredentialStorageKind.unknown,
    );
    expect(shown(), ['Sign-in storage has not been checked.', null]);
  });
}

final _moving = <UploadGroup, int>{
  const SameStateUploads(UploadItemState.transferring): 1,
  const SameStateUploads(UploadItemState.receiving): 1,
  const SameStateUploads(UploadItemState.allocated): 1,
  const SameStateUploads(UploadItemState.reviewReady): 3,
  const SameStateUploads(UploadItemState.imported): 9,
};

void _uploadTests() {
  test('the uploads say what moves and what is ready, but first what needs the '
      'person, and else what waits', () async {
    final page = await SyncStorageHarness.open();
    for (final (
          UploadDiagnostics counts,
          Map<UploadGroup, int>? groups,
          summary,
        )
        in [
          (
            uploads(pending: 2),
            _moving,
            ['2 uploading', '1 waiting', '3 ready for review'],
          ),
          (
            uploads(),
            {const SameStateUploads(UploadItemState.reviewReady): 1200},
            ['1,200 ready for review'],
          ),
          (
            uploads(pending: 2, quarantined: 1),
            _moving,
            ['1 upload needs your attention'],
          ),
          (
            uploads(pending: 2),
            {const SameStateUploads(UploadItemState.allocated): 2},
            ['2 uploads waiting to send'],
          ),
          (
            uploads(waitingForFolder: 1, preparing: 2),
            const <UploadGroup, int>{},
            ['1 upload waiting for its folder'],
          ),
          (uploads(preparing: 2), null, ['2 uploads being prepared']),
          (uploads(), null, ['Nothing waiting to send']),
        ]) {
      await page.setUploads(counts, groups);
      expect(page.part(.uploads).summary, summary);
    }
  });

  test('the details of the uploads have every count', () async {
    final page = await SyncStorageHarness.open();
    await page.setUploads(
      uploads(
        pending: 1203,
        quarantined: 2,
        waitingForFolder: 4,
        preparing: 5,
        earlierSignIn: 1,
      ),
    );
    final details = page.part(.uploads).details!;
    expect(details.lines.map(textOf), [
      'Waiting to send: 1,203',
      'Need your attention: 2',
      'Uploads being prepared: 5',
      'Uploads waiting for their folder: 4',
      'From an earlier sign-in: 1',
    ]);
    expect(details.offersRetry, isFalse);
  });
}

void _cleanupTests() {
  test('the clean-up says how many files are still to be deleted', () async {
    final page = await SyncStorageHarness.open();
    for (final (pending, summary, line) in const [
      (3, 'Storage cleanup pending (3)', 'Files still to delete: 3'),
      (0, 'Nothing pending', 'Files still to delete: 0'),
    ]) {
      page.cleanup = pending;
      final part = page.part(.cleanup);
      expect(part.summary, [summary]);
      expect(part.details!.lines.map(textOf), [line]);
    }
  });
}
