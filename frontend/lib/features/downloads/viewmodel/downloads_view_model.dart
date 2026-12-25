import 'dart:async';

import 'package:frontend/features/downloads/viewmodel/build_downloads_state.dart';
import 'package:frontend/features/downloads/viewmodel/download_quality_prompt.dart';
import 'package:frontend/features/downloads/viewmodel/download_quality_view_model.dart';
import 'package:frontend/features/downloads/viewmodel/downloads_commands.dart';
import 'package:frontend/features/downloads/viewmodel/downloads_reading.dart';
import 'package:frontend/features/downloads/viewmodel/downloads_state.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/toast_message.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/track_names.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/services/download_manager.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/library_actions.dart';
import 'package:frontend/services/stale_downloads_provider.dart';
import 'package:riverpod/riverpod.dart';

/// The Downloads page. All it shows is the model's, so it ends with its last
/// listener and nothing is lost.
class DownloadsViewModel extends ViewModel<DownloadsState>
    implements DownloadsCommands {
  late DownloadsReading _reading;

  DownloadManager get _downloads => ref.read(downloadManagerProvider);

  @override
  DownloadsState build() {
    _reading = watchDownloadsReading(ref);
    return buildDownloadsState(_reading);
  }

  @override
  Future<QualityAnswer> askQuality(QualityPurpose purpose) =>
      _quality.askQuality(purpose);

  @override
  void chooseQuality(String quality) => _quality.chooseQuality(quality);

  @override
  void cancelQuality() => _quality.cancelQuality();

  /// Also asked from other pages, so it goes on when this ends.
  DownloadQualityCommands get _quality =>
      ref.read(downloadQualityCommandsProvider);

  @override
  void pressDownloadMusic() => ref
      .read(effectsCommandsProvider)
      .open(const OpenLibrary(pick: PickPurpose.download));

  @override
  void pressCancel(String id) {
    // Each leaves a job of the other kind alone, so one that has started since
    // the page was drawn is cancelled too.
    _downloads.cancelQueued(id);
    unawaited(_downloads.cancelActive(id));
  }

  @override
  void pressCancelAlbum(int albumId) => _downloads.cancelQueuedJobs([
    for (final job in _downloads.state.jobs)
      if (rowAlbumOf(job) == albumId) job.uuidId,
  ]);

  @override
  void pressTryAgain(String id) {
    final isOffered = state.finished.any(
      (row) => row is FailedDownloadRow && row.id == id && row.offersTryAgain,
    );
    if (!isOffered) return;
    _run(
      () async => await _downloads.retryFailed(id) ? null : trackGoneMessage,
      failure: trackDownloadFailedMessage,
    );
  }

  @override
  void pressClear() => _downloads.clearFinished();

  @override
  void pressRedownloadChanged(String id) =>
      _redownloadChanged(_offeredChanged.where((track) => track.uuidId == id));

  @override
  void pressRedownloadAllChanged() => _redownloadChanged(_offeredChanged);

  Iterable<TrackUI> get _offeredChanged => _withIds(_reading.changed, {
    for (final row in state.changed)
      if (row.offersRedownload) row.id,
  });

  void _redownloadChanged(Iterable<TrackUI> tracks) => _redownload(
    tracks,
    _downloads.redownloadStale,
    queuedMessage: redownloadQueuedMessage,
  );

  @override
  void pressDismissChanged(String id) => _dismiss([
    for (final row in state.changed)
      if (row.id == id) id,
  ]);

  @override
  void pressDismissAllChanged() =>
      _dismiss([for (final row in state.changed) row.id]);

  void _dismiss(List<String> ids) => _run(() async {
    await ref.read(dismissStaleDownloadsProvider)(ids);
    return null;
  }, failure: _dismissFailedMessage(ids.length));

  @override
  void pressRedownloadDamaged(String id) =>
      _redownloadDamaged(_offeredDamaged.where((track) => track.uuidId == id));

  @override
  void pressRedownloadAllDamaged() => _redownloadDamaged(_offeredDamaged);

  Iterable<TrackUI> get _offeredDamaged => _withIds(_reading.damaged, {
    for (final row in state.damaged)
      if (row.offersRedownload) row.id,
  });

  void _redownloadDamaged(Iterable<TrackUI> tracks) =>
      _redownload(tracks, _downloads.redownloadDamaged, queuedMessage: null);

  @override
  void pressDeleteDamaged(String id) {
    for (final track in _withIds(_reading.damaged, {id})) {
      _run(() async {
        await _downloads.deleteDownload(id);
        return null;
      }, failure: deleteDownloadsFailedMessage(TrackScope(track)));
    }
  }

  Iterable<TrackUI> _withIds(List<TrackUI>? tracks, Set<String> ids) =>
      tracks?.where((track) => ids.contains(track.uuidId)) ?? const [];

  /// Downloads [offered] again with [redownload], and tells how many could not
  /// be queued or, when all are, [queuedMessage].
  void _redownload(
    Iterable<TrackUI> offered,
    Future<int> Function(List<TrackUI>, {required String fallbackQuality})
    redownload, {
    required String? queuedMessage,
  }) {
    final tracks = [...offered];
    if (tracks.isEmpty) return;
    _run(() async {
      final failed = await redownload(
        tracks,
        fallbackQuality: _reading.quality,
      );
      return redownloadResultMessage((failed: failed, total: tracks.length)) ??
          queuedMessage;
    }, failure: redownloadFailedMessage);
  }

  /// Runs [action], and shows the sentence it ends with, if any, or [failure]
  /// when it throws. The page may have gone by then, so [action] uses [ref]
  /// only before it first waits.
  void _run(Future<String?> Function() action, {required String failure}) {
    final effects = ref.read(effectsCommandsProvider);
    unawaited(() async {
      String? outcome;
      final failed = await failureMessageOf(
        () async => outcome = await action(),
        failure,
      );
      if (failed ?? outcome case final message?) {
        effects.showToast(ToastMessage(message));
      }
    }());
  }
}

String _dismissFailedMessage(int count) => count == 1
    ? "Couldn't dismiss the changed download."
    : "Couldn't dismiss the changed downloads.";

final downloadsStateProvider =
    NotifierProvider.autoDispose<DownloadsViewModel, DownloadsState>(
      DownloadsViewModel.new,
    );

final downloadsCommandsProvider = Provider.autoDispose<DownloadsCommands>(
  (ref) => ref.watch(downloadsStateProvider.notifier),
);
