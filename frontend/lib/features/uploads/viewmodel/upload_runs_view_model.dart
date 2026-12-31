import 'dart:async';

import 'package:collection/collection.dart';
import 'package:frontend/features/uploads/viewmodel/upload_runs_state.dart';
import 'package:frontend/features/uploads/viewmodel/uploads_commands.dart';
import 'package:frontend/features/uploads/viewmodel/uploads_notice_view_model.dart';
import 'package:frontend/features/uploads/viewmodel/uploads_reading.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/keep_while_open.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/models/uploads_notice.dart';
import 'package:frontend/services/uploads/dismissed_uploads.dart';
import 'package:frontend/services/uploads/upload_cancel_text.dart';
import 'package:frontend/services/uploads/upload_files_done.dart';
import 'package:frontend/services/uploads/upload_folder_walk.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:frontend/services/uploads/upload_manager.dart';
import 'package:frontend/services/uploads/upload_status_text.dart';
import 'package:frontend/services/uploads/uploads_overview.dart';
import 'package:riverpod/riverpod.dart';

/// The uploads of the Uploads page as wholes.
class UploadRunsViewModel extends ViewModel<UploadRunsState>
    with UploadActions<UploadRunsState>
    implements UploadRunsCommands {
  UploadsOverview? get _overview => ref.read(uploadsReadingProvider).overview;

  /// The upload the cancel question is about; null when it is closed.
  String? _askedRunId;

  @override
  UploadRunsState build() {
    keepWhileOpen(ref, const OpenUploads());
    watchNotice();
    ref.watch(uploadsReadingProvider);
    return _currentState();
  }

  UploadRunsState _currentState() {
    final asked = _runOf(_askedRunId);
    // Else it would open again with the upload.
    if (asked == null || !(asked.offersCancel || asked.nothingLeftToCancel)) {
      _askedRunId = null;
    }
    return UploadRunsState(
      runs: [
        for (final run in _overview?.runs ?? const <UploadRunSummary>[])
          _entryOf(run),
      ],
      otherDeviceUploads: [
        for (final batch
            in _overview?.otherBatches ?? const <UploadBatchSummary>[])
          UploadBatchEntry(
            id: batch.batchUuid,
            name: batch.title,
            tallyText: batch.tallyLine,
            failedImports: batch.importFailed,
            isRetryingImports: isRunning(_retryOfBatch(batch.batchUuid)),
            offersReview: batch.reviewBatchUuid != null,
          ),
      ],
      cancelQuestion: _askedRunId == null ? null : _questionOf(asked!),
    );
  }

  UploadRunEntry _entryOf(UploadRunSummary run) => UploadRunEntry(
    id: run.runId,
    name: run.label,
    isFolder: run.isFolder,
    statusText:
        runLine(
          run,
          connected: _overview!.serverActionsEnabled,
          serverOffersUploads:
              _overview!.availability != UploadsAvailability.notAdvertised,
        ) ??
        run.notAddedLine,
    tallyText: run.tallyLine,
    progress: _progressOf(run),
    ignoredText: _ignoredTextOf(run),
    limitText: overLimitAdviceText(run),
    failedImports: run.importFailed,
    isRetryingImports: isRunning(_retryOfRun(run.runId)),
    offersReview: run.reviewBatchUuids.isNotEmpty,
    offersChooseFolder: run.offersFolderPick,
    offersCancel: run.offersCancel,
    offersDismiss: run.offersDismiss,
  );

  static UploadRunProgress? _progressOf(UploadRunSummary run) {
    if (run.state == UploadRunState.cancelled) return null;
    return switch ((run.filesDone, run.filesFound)) {
      (final done?, final found?) when found > 0 => UploadRunProgress(
        done: done,
        total: found,
      ),
      _ => null,
    };
  }

  String? _ignoredTextOf(UploadRunSummary run) =>
      switch (ref.read(uploadsReadingProvider).ignoredFiles[run.runId]) {
        final files? when files > 0 => otherFilesIgnoredText(files),
        _ => null,
      };

  static CancelRunQuestion _questionOf(UploadRunSummary run) =>
      run.nothingLeftToCancel
      ? const CancelRunQuestion(
          title: cancelRunTitle,
          text: cancelRunNothingLeftText,
          confirmLabel: null,
          closeLabel: cancelRunCloseLabel,
        )
      : CancelRunQuestion(
          title: cancelRunTitle,
          text: cancelRunBoxText(
            toCancel: run.cancelCount,
            kept: run.keptCount,
          ),
          confirmLabel: cancelRunConfirmLabel,
          closeLabel: cancelRunKeepLabel,
        );

  static Object _retryOfRun(String runId) => ('retry run', runId);

  static Object _retryOfBatch(String batchUuid) => ('retry batch', batchUuid);

  UploadRunSummary? _runOf(String? runId) =>
      _overview?.runs.firstWhereOrNull((run) => run.runId == runId);

  UploadBatchSummary? _batchOf(String batchUuid) => _overview?.otherBatches
      .firstWhereOrNull((batch) => batch.batchUuid == batchUuid);

  bool get _canUseServer => _overview?.serverActionsEnabled ?? false;

  @override
  void onRunningChanged() => state = _currentState();

  @override
  void pressReviewRun(String runId) {
    final batches = _runOf(runId)?.reviewBatchUuids ?? const [];
    if (batches.isEmpty) return;
    _review(
      OpenUploadReview(
        batchUuid: batches.first,
        runId: runId,
        moreBatches: [...batches.skip(1)],
      ),
    );
  }

  @override
  void pressReviewBatch(String batchUuid) {
    if (_batchOf(batchUuid)?.reviewBatchUuid case final toReview?) {
      _review(OpenUploadReview(batchUuid: toReview));
    }
  }

  void _review(OpenUploadReview review) {
    if (_canUseServer) ref.read(effectsCommandsProvider).open(review);
  }

  @override
  void pressRetryRunImports(String runId) => _retryImports(
    _retryOfRun(runId),
    failed: _runOf(runId)?.importFailed,
    runId: runId,
  );

  @override
  void pressRetryBatchImports(String batchUuid) => _retryImports(
    _retryOfBatch(batchUuid),
    failed: _batchOf(batchUuid)?.importFailed,
    batchUuid: batchUuid,
  );

  void _retryImports(
    Object key, {
    required int? failed,
    String? runId,
    String? batchUuid,
  }) {
    if (!_canUseServer || (failed ?? 0) == 0) return;
    final manager = ref.read(uploadManagerProvider);
    unawaited(
      run(key, () async {
        // Also after a failure, which can follow files already sent: else
        // Retry stays with the old number until the next regular read.
        final retried = await manager
            .retryFailedImports(runId: runId, batchUuid: batchUuid)
            .whenComplete(manager.pollNow);
        return UploadsNotice(
          retryFailedImportsText(retried.sent, kept: retried.kept),
        );
      }),
    );
  }

  @override
  void pressCancelRun(String runId) {
    if (_runOf(runId)?.offersCancel != true) return;
    _askedRunId = runId;
    ref.read(uploadManagerProvider).pollNow();
    state = _currentState();
  }

  @override
  void confirmCancelRun() {
    final asked = _runOf(_askedRunId);
    closeCancelQuestion();
    if (asked == null || asked.nothingLeftToCancel) return;
    final manager = ref.read(uploadManagerProvider);
    unawaited(
      run(('cancel', asked.runId), () async {
        await manager.cancelRun(asked.runId);
        return null;
      }),
    );
  }

  @override
  void closeCancelQuestion() {
    _askedRunId = null;
    state = _currentState();
  }

  @override
  void pressDismissRun(String runId) {
    final ended = _runOf(runId);
    if (ended == null || !ended.offersDismiss) return;
    final dismissed = ref.read(dismissedUploadsProvider.notifier);
    unawaited(
      run(('dismiss', runId), () async {
        await dismissed.dismiss(runId);
        return null;
      }),
    );
  }
}

final uploadRunsStateProvider =
    NotifierProvider.autoDispose<UploadRunsViewModel, UploadRunsState>(
      UploadRunsViewModel.new,
    );

final uploadRunsCommandsProvider = Provider.autoDispose<UploadRunsCommands>(
  (ref) => ref.watch(uploadRunsStateProvider.notifier),
);
