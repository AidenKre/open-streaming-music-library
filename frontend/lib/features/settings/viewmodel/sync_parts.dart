import 'package:frontend/features/settings/viewmodel/sync_storage_state.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/models/credential_storage_status.dart';
import 'package:frontend/models/device_time_text.dart';
import 'package:frontend/models/history_event.dart';
import 'package:frontend/models/track_names.dart';
import 'package:frontend/models/upload_group.dart';
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/services/history/history_diagnostics.dart';
import 'package:frontend/services/storage/owned_file_cleanup_providers.dart';
import 'package:frontend/services/uploads/upload_diagnostics.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';

/// How a part stands, and what there is to open; null while it is not known.
typedef SyncPartFacts = ({List<String> summary, SyncPartDetails? details})?;

SyncPartFacts historyFacts(
  HistoryDiagnostics? history,
  DeviceTimeFormatter times, {
  required bool isOffline,
}) {
  if (history == null) return null;
  EventCopy copyOf(HistoryEventPayload event) =>
      _copyOf(event, history.trackNames, times);
  return (
    summary: [history.summary],
    details: SyncPartDetails(
      lines: [
        _count('Waiting to upload', history.pending),
        _count('Held back', history.quarantined),
        if (history.frozenListens > 0)
          _count('Listens waiting to be saved', history.frozenListens),
      ],
      // In words: the errors themselves are not for a person to read.
      failures: [
        if (history.lastError != null) 'Last sync failed',
        if (history.listenError != null) 'A listen could not be saved',
      ],
      explanations: [
        'Listening time is saved as you play. If the app is closed '
            'unexpectedly, about the last 5 seconds of playback may not be '
            'counted (more if the system suspended the app).',
        if (history.waitingForServerSupport) ...const [
          'Waiting for server history support',
          'This server does not sync listening history yet. This device keeps '
              'every event and uploads them once the server supports history '
              'sync.',
        ],
        if (history.serverRegressed) ...const [
          "The server's history looks restored from an older backup. To "
              'recover, reset this device with Settings → Disconnect and sign '
              "in again; history this device hasn't uploaded yet may be lost.",
          'Restore detection is best effort: writes from other clients can '
              'raise the server revision past this device’s cursor and hide a '
              'restored backup.',
        ],
      ],
      conflicts: [
        for (final (:local, :server) in history.conflicts)
          ConflictState(
            eventUuid: server.payload.eventUuid,
            onThisDevice: copyOf(local),
            onServer: copyOf(server.payload),
          ),
      ],
      offersRetry: true,
      retryOffReason: isOffline ? unavailableOfflineMessage : null,
    ),
  );
}

EventCopy _copyOf(
  HistoryEventPayload event,
  Map<String, String> trackNames,
  DeviceTimeFormatter times,
) => EventCopy(
  event: [
    event.kind,
    event.entityType,
    trackNames[event.entityRef] ?? unknownTrackName,
  ],
  occurredAt: times.dateTime(event.occurredAt),
  lengths: [
    switch (event.secondsPlayed) {
      null => 'unknown time played',
      final seconds => '${_secondsText(seconds)} played',
    },
    switch (event.trackLength) {
      null => 'track length: unknown',
      final seconds => 'track length: ${_secondsText(seconds)}',
    },
  ],
);

/// '100 s' for a whole number, else '30.5 s'.
String _secondsText(double seconds) =>
    '${seconds == seconds.truncateToDouble() ? seconds.toInt() : seconds} s';

SyncPartFacts signInFacts(CredentialStorageStatus status) {
  final place = switch (status.kind) {
    CredentialStorageKind.unknown => null,
    CredentialStorageKind.secure => 'Secure storage',
    CredentialStorageKind.fallbackFile => 'An owner-only file',
  };
  return (
    summary: [status.diagnosticsLine],
    details: place == null
        ? null
        : SyncPartDetails(
            lines: [
              LabelledFacts('Stored in', [place]),
              if (status.reason case final reason?)
                LabelledFacts('Reason', [reason]),
            ],
          ),
  );
}

/// [groups] are the rows of the Uploads list; null while they are not known.
SyncPartFacts uploadsFacts(
  UploadDiagnostics? uploads,
  Map<UploadGroup, int>? groups,
) {
  if (uploads == null) return null;
  return (
    summary: uploads.quarantined > 0
        ? [uploads.summary]
        : _movingUploads(groups ?? const {}) ?? [uploads.summary],
    details: SyncPartDetails(
      lines: [
        _count('Waiting to send', uploads.pending),
        _count('Need your attention', uploads.quarantined),
        _count('Uploads being prepared', uploads.preparing),
        _count('Uploads waiting for their folder', uploads.waitingForFolder),
        _count('From an earlier sign-in', uploads.earlierSignIn),
      ],
    ),
  );
}

/// The numbers that the Uploads page has. Null while none is sent and none is
/// ready for review.
List<String>? _movingUploads(Map<UploadGroup, int> groups) {
  final uploading = UploadIntentStore.countUnder(groups, .uploading);
  final waiting = UploadIntentStore.countUnder(groups, .waiting);
  final ready =
      groups[const SameStateUploads(UploadItemState.reviewReady)] ?? 0;
  if (uploading == 0 && ready == 0) return null;
  return [
    if (uploading > 0) '${formatCount(uploading)} uploading',
    if (waiting > 0) '${formatCount(waiting)} waiting',
    if (ready > 0) '${formatCount(ready)} ready for review',
  ];
}

SyncPartFacts cleanupFacts(int? pending) => pending == null
    ? null
    : (
        summary: [storageCleanupText(pending)],
        details: SyncPartDetails(
          lines: [_count('Files still to delete', pending)],
        ),
      );

LabelledFacts _count(String label, int count) =>
    LabelledFacts(label, [formatCount(count)]);
