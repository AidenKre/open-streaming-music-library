import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:frontend/api/api_client_provider.dart';
import 'package:frontend/models/credential_storage_status.dart';
import 'package:frontend/models/downloads_usage.dart';
import 'package:frontend/models/history_event.dart';
import 'package:frontend/models/ui/album_downloads.dart';
import 'package:frontend/models/upload_group.dart';
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/providers/credential_storage_status_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/browse_repository.dart';
import 'package:frontend/scenarios/fakes/downloads_fakes.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';
import 'package:frontend/services/clock.dart';
import 'package:frontend/services/history/history_diagnostics.dart';
import 'package:frontend/services/last_syncs.dart';
import 'package:frontend/services/library_shuffle.dart';
import 'package:frontend/services/live_value.dart';
import 'package:frontend/services/storage/owned_file_cleanup_providers.dart';
import 'package:frontend/services/uploads/upload_diagnostics.dart';
import 'package:frontend/services/uploads/uploads_overview_provider.dart';

/// What the page Sync & storage is made from, in memory: 70 downloads on a
/// device of 32 GB, syncs of 3 December in UTC, and a history sync that failed
/// and waits for the answer to a conflict.
class ScenarioSyncStorage implements HistoryDiagnosticsActions {
  final _history = ValueNotifier(
    HistoryDiagnostics(
      lastError: 'no answer',
      conflicts: [
        (
          local: _event(secondsPlayed: 30.5),
          server: HistoryServerEvent(
            payload: _event(secondsPlayed: 99),
            revision: 5,
            receivedAt: 0,
          ),
        ),
      ],
      trackNames: const {'late-moon': 'Late Moon — Lantern Coast'},
    ),
  );
  final _downloads = ScenarioDownloads(
    changed: sampleLibrary.singles.take(3).toList(),
    usage: const DownloadsUsage(
      trackCount: 70,
      bytes: 352000000,
      quality: '192',
    ),
    volumeBytes: 32000000000,
  );
  final _hasDownloads = ValueNotifier(true);

  static HistoryEventPayload _event({required double secondsPlayed}) =>
      HistoryEventPayload(
        eventUuid: 'late-moon-play',
        kind: 'play',
        entityType: 'track',
        entityRef: 'late-moon',
        occurredAt: DateTime.utc(2026, 12, 3, 18).millisecondsSinceEpoch,
        secondsPlayed: secondsPlayed,
      );

  @override
  Future<void> retry() async =>
      _history.value = HistoryDiagnostics(conflicts: _history.value.conflicts);

  @override
  Future<void> keepServerVersion(HistoryServerEvent server) async =>
      _history.value = HistoryDiagnostics(lastError: _history.value.lastError);

  void deleteDownloads() {
    _hasDownloads.value = false;
    _downloads.usage = const DownloadsUsage(
      trackCount: 0,
      bytes: 0,
      quality: null,
    );
  }

  List<Override> get overrides => [
    ..._downloads.overrides,
    sessionUrlProvider.overrideWithValue('https://music.example.net'),
    zoneOffsetProvider.overrideWithValue((_) => Duration.zero),
    historyDiagnosticsProvider.overrideWith(
      (ref) => Stream.value(liveValue(ref, _history)),
    ),
    historyDiagnosticsActionsProvider.overrideWithValue(this),
    credentialStorageStatusProvider.overrideWithValue(
      ValueNotifier(
        const CredentialStorageStatus(CredentialStorageKind.secure),
      ),
    ),
    uploadDiagnosticsProvider.overrideWithValue(
      const AsyncData(
        UploadDiagnostics(
          pending: 3,
          quarantined: 0,
          waitingForFolder: 0,
          preparing: 0,
          earlierSignIn: 0,
        ),
      ),
    ),
    uploadStateCountsProvider.overrideWithValue(
      AsyncData<Map<UploadGroup, int>?>({
        const SameStateUploads(UploadItemState.transferring): 2,
        const SameStateUploads(UploadItemState.allocated): 1,
        const SameStateUploads(UploadItemState.reviewReady): 1,
      }),
    ),
    ownedFileCleanupPendingCountProvider.overrideWithValue(const AsyncData(0)),
    lastSyncsProvider.overrideWithBuild(
      (_, _) => LastSyncs(
        endedAt: {
          SyncJob.library: DateTime.utc(2026, 12, 3, 18, 4),
          SyncJob.history: DateTime.utc(2026, 12, 3, 18, 4),
          SyncJob.downloadCheck: DateTime.utc(2026, 12, 3, 17, 58),
        },
        listensSent: 8,
      ),
    ),
    libraryTrackCountProvider.overrideWithValue(const AsyncData(219)),
    browseRepositoryProvider.overrideWith(
      (ref) => _AlbumDownloads(hasAny: liveValue(ref, _hasDownloads)),
    ),
  ];
}

/// Answers only which albums have downloads: 23 of them, or none.
class _AlbumDownloads implements BrowseRepository {
  const _AlbumDownloads({required this.hasAny});

  final bool hasAny;

  static const _largest = [
    ('Low Tide Hymns', 4, 25000000),
    ('Salt and Signal', 4, 22000000),
    ('White Room', 3, 21000000),
    ('Hollow Season', 3, 20000000),
    ('Ferry Songs', 4, 20000000),
  ];

  @override
  Stream<DownloadsByAlbum> watchDownloadsByAlbum({
    Iterable<int>? albumIds,
    int? limit,
  }) => Stream.value((
    albums: [
      if (hasAny)
        for (final (index, (title, tracks, bytes)) in _largest.indexed)
          AlbumDownloads(
            albumId: index,
            title: title,
            trackCount: tracks,
            bytes: bytes,
          ),
    ],
    albumCount: hasAny ? 23 : 0,
  ));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
