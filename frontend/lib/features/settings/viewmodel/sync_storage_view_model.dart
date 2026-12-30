import 'dart:async';

import 'package:collection/collection.dart';
import 'package:frontend/api/api_client_provider.dart';
import 'package:frontend/features/settings/viewmodel/sync_parts.dart';
import 'package:frontend/features/settings/viewmodel/sync_storage_state.dart';
import 'package:frontend/models/app/confirm_prompt.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/keep_while_open.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/app/toast_message.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/models/byte_text.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/models/device_time_text.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/track_names.dart';
import 'package:frontend/models/ui/album_downloads.dart';
import 'package:frontend/providers/credential_storage_status_provider.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/clock.dart';
import 'package:frontend/services/device_storage.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/history/history_diagnostics.dart';
import 'package:frontend/services/last_syncs.dart';
import 'package:frontend/services/library_actions.dart' show failureMessageOf;
import 'package:frontend/services/library_shuffle.dart';
import 'package:frontend/services/library_sync_status.dart';
import 'package:frontend/services/live_value.dart';
import 'package:frontend/services/session/server_name.dart';
import 'package:frontend/services/stale_downloads_provider.dart';
import 'package:frontend/services/storage/owned_file_cleanup_providers.dart';
import 'package:frontend/services/uploads/upload_diagnostics.dart';
import 'package:frontend/services/uploads/uploads_overview_provider.dart';
import 'package:riverpod/riverpod.dart';

/// What the user can do on the page Sync & storage.
abstract interface class SyncStorageCommands {
  /// Shows the details of [part], or puts them away.
  void toggleDetails(SyncPart part);

  /// Has the sync of the listening history try again at once.
  void retryHistory();

  /// Asks whether the server's copy of the event of a conflict replaces the one
  /// of this device. Does nothing once the conflict is gone.
  void keepServerVersion(String eventUuid);

  /// Opens the library with only its downloads.
  void openDownloaded();
}

/// The page Sync & storage. It lives as long as the page is open on some tab.
class SyncStorageViewModel extends ViewModel<SyncStorageState>
    implements SyncStorageCommands {
  final _open = <SyncPart>{};

  @override
  SyncStorageState build() {
    keepWhileOpen(ref, const OpenSyncDiagnostics());
    ref.watch(_closedPageProvider);
    return _currentState();
  }

  SyncStorageState _currentState() {
    final closed = ref.read(_closedPageProvider);
    return closed.withParts([
      for (final part in closed.parts)
        SyncPartState(
          part.part,
          summary: part.summary,
          details: part.details,
          isOpen: part.details != null && _open.contains(part.part),
        ),
    ]);
  }

  @override
  void toggleDetails(SyncPart part) {
    if (!_open.remove(part)) _open.add(part);
    state = _currentState();
  }

  @override
  void retryHistory() => unawaited(
    _run(
      ref.read(historyDiagnosticsActionsProvider).retry,
      ref.read(effectsCommandsProvider),
      "Couldn't retry the history sync.",
    ),
  );

  @override
  void keepServerVersion(String eventUuid) {
    final conflict = ref
        .read(historyDiagnosticsProvider)
        .value
        ?.conflicts
        .firstWhereOrNull((pair) => pair.server.payload.eventUuid == eventUuid);
    if (conflict == null) return;
    final actions = ref.read(historyDiagnosticsActionsProvider);
    final effects = ref.read(effectsCommandsProvider);
    ref
        .read(promptCommandsProvider)
        .publish(
          ConfirmPrompt(
            title: "Keep the server's version?",
            body:
                "This device's copy of the event is replaced with the "
                "server's.",
            confirmLabel: "Keep the server's version",
            onConfirm: () => unawaited(
              _run(
                () => actions.keepServerVersion(conflict.server),
                effects,
                "Couldn't keep the server's version.",
              ),
            ),
            onCancel: () {},
          ),
        );
  }

  /// Does [action], and has [effects] say [failure] when it does not go
  /// through, also when the page is closed by then.
  static Future<void> _run(
    Future<void> Function() action,
    EffectsCommands effects,
    String failure,
  ) async {
    final message = await failureMessageOf(action, failure);
    if (message != null) effects.showToast(ToastMessage(message));
  }

  @override
  void openDownloaded() => ref
      .read(effectsCommandsProvider)
      .open(const OpenLibrary(downloadedOnly: true));
}

/// The page with every part closed.
final _closedPageProvider = Provider.autoDispose<SyncStorageState>((ref) {
  final times = DeviceTimeFormatter(offsetAt: ref.watch(zoneOffsetProvider));
  return SyncStorageState(
    parts: [for (final part in SyncPart.values) _partOf(ref, part, times)],
    recentSyncs: _recentSyncs(ref, times),
    libraryProblem: switch (ref.watch(syncLineProvider)) {
      SyncFailedLine(:final message) ||
      SyncRefusedLine(:final message) ||
      ServerRestoredLine(:final message) => message,
      NoSyncLine() || SyncingLine() || ListensRestoredLine() => null,
    },
    usage: ref.watch(downloadedStatsProvider).value,
    volumeBytes: ref.watch(downloadsVolumeBytesProvider).value,
    serverName: serverNameOf(ref.watch(apiClientProvider).baseUrl),
    largestAlbums: _largestOf(ref.watch(_largestDownloadsProvider).value),
  );
});

SyncPartState _partOf(Ref ref, SyncPart part, DeviceTimeFormatter times) {
  final facts = switch (part) {
    .history => historyFacts(
      ref.watch(historyDiagnosticsProvider).value,
      times,
      isOffline: ref.watch(offlineModeProvider),
    ),
    .signIn => signInFacts(
      liveValue(ref, ref.watch(credentialStorageStatusProvider)),
    ),
    .uploads => uploadsFacts(
      ref.watch(uploadDiagnosticsProvider).value,
      ref.watch(uploadStateCountsProvider).value,
    ),
    .cleanup => cleanupFacts(
      ref.watch(ownedFileCleanupPendingCountProvider).value,
    ),
  };
  if (facts == null) return SyncPartState(part);
  return SyncPartState(part, summary: facts.summary, details: facts.details);
}

List<LabelledFacts> _recentSyncs(Ref ref, DeviceTimeFormatter times) {
  final syncs = ref.watch(lastSyncsProvider).value;
  if (syncs == null) return const [];
  final tracks = ref.watch(libraryTrackCountProvider).value;
  final changed = ref.watch(staleDownloadsProvider).value?.length;
  (String, String?) wordsOf(SyncJob job) => switch (job) {
    .library => (
      'Library',
      tracks == null ? null : MediaKind.tracks.countLine(tracks),
    ),
    .history => ('Listening history', _counted(syncs.listensSent, 'sent')),
    // The check looks for the files alone, so it cannot say that no track
    // changed.
    .downloadCheck => (
      'Downloads checked',
      changed == 0 ? null : _counted(changed, 'changed'),
    ),
  };
  return [
    for (final job in SyncJob.values)
      if (syncs.endedAt[job] case final endedAt?)
        if (wordsOf(job) case (final label, final found))
          LabelledFacts(label, [
            times.dateTime(endedAt.millisecondsSinceEpoch),
            ?found,
          ]),
  ];
}

String? _counted(int? count, String word) =>
    count == null ? null : '${formatCount(count)} $word';

LargestAlbums? _largestOf(DownloadsByAlbum? downloads) {
  if (downloads == null || downloads.albums.isEmpty) return null;
  final (:albums, :albumCount) = downloads;
  return LargestAlbums([
    for (final album in albums)
      LabelledFacts(album.title ?? unknownAlbumName, [
        MediaKind.tracks.countLine(album.trackCount),
        if (album.bytes case final bytes?) formatBytesBriefly(bytes),
      ]),
  ], moreCount: albumCount - albums.length);
}

/// How many albums the page lists.
const _albumLimit = 5;

final _largestDownloadsProvider = StreamProvider.autoDispose<DownloadsByAlbum>(
  (ref) => ref
      .watch(browseRepositoryProvider)
      .watchDownloadsByAlbum(limit: _albumLimit),
);

final syncStorageStateProvider =
    NotifierProvider.autoDispose<SyncStorageViewModel, SyncStorageState>(
      SyncStorageViewModel.new,
    );

final syncStorageCommandsProvider = Provider.autoDispose<SyncStorageCommands>(
  (ref) => ref.watch(syncStorageStateProvider.notifier),
);
