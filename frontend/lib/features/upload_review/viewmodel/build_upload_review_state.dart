import 'package:frontend/features/upload_review/viewmodel/review_files.dart';
import 'package:frontend/features/upload_review/viewmodel/upload_review_reading.dart';
import 'package:frontend/features/upload_review/viewmodel/upload_review_state.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app_info.dart';
import 'package:frontend/models/audio_preview.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/models/upload_duplicate_banners.dart';
import 'package:frontend/models/upload_review_text.dart';
import 'package:frontend/services/uploads/upload_review_rules.dart';
import 'package:frontend/services/uploads/uploads_overview.dart';

/// What the view model itself holds of the review.
typedef ReviewProgress = ({
  /// Null unless the files could not be read.
  ErrorStatus? failure,
  MetadataEdit edit,
  UploadPicture? picture,
  bool writesTags,
  bool isSending,

  /// The library's track of a file on screen or of the outcome.
  TrackUI? Function(String? itemUuid) trackOf,
  ({String itemUuid, String text})? outcome,
  String? notice,
});

/// The state of the review; [view] is of the file on screen, null without one.
UploadReviewState buildUploadReviewState(
  UploadReviewReading reading,
  ReviewFiles files,
  ReviewItemView? view,
  ReviewProgress progress,
) => UploadReviewState(
  status:
      progress.failure ??
      (!files.isRead
          ? const LoadingStatus()
          : files.total == 0
          ? const EmptyStatus(message: nothingToReviewText)
          : const ReadyStatus()),
  positionText: view == null
      ? null
      : reviewPositionText(files.position, files.total),
  file: view == null
      ? null
      : _fileOf(
          view,
          trackUuid: progress.trackOf(view.itemUuid)?.uuidId,
          isSending: progress.isSending,
        ),
  picture: progress.picture,
  tags: reading.tags,
  stored: _storedTagsOf(files.current, reading.tags),
  edit: progress.edit,
  suggestions: reading.suggestions,
  tagWriting: TagWriting(
    isOn: progress.writesTags && view?.tagWriteSupported != false,
    canChange:
        view != null &&
        view.reviewable &&
        view.tagWriteSupported != false &&
        !progress.isSending,
    text: tagWritingText(isSupported: view?.tagWriteSupported),
  ),
  preview: _previewOf(view, reading.preview),
  isSending: progress.isSending,
  canGoBack: files.neighbour(-1) != null,
  canGoOn: files.neighbour(1) != null,
  hasNewFiles: files.hasNewFiles(reading.overview),
  outcome: switch (progress.outcome) {
    null => null,
    (:final itemUuid, :final text) => ReviewOutcome(
      text: text,
      trackUuid: progress.trackOf(itemUuid)?.uuidId,
    ),
  },
  duplicateSummary: files.isRead ? files.duplicateSummary : null,
  notice: progress.notice,
  syncLine: reading.syncLine,
  canRefresh: !reading.isOffline,
);

/// The file on screen as the review's rules see it now; null without one.
ReviewItemView? reviewItemViewOf(
  ReviewFiles files,
  UploadsOverview? overview, {
  required Set<DuplicateGroup> Function(UploadItem file) chosenFor,
  required int nowUtcMs,
  required bool hasEdit,
}) {
  final file = files.current;
  if (file == null) return null;
  return ReviewItemView.of(
    item: file,
    intent: files.heardOfCurrent,
    online: overview?.networkActionsEnabled ?? false,
    chosen: chosenFor(file),
    sameUpload: files.batches,
    nowUtcMs: nowUtcMs,
    otherDeviceSending: overview?.otherDeviceSending ?? const {},
    transfersPaused: overview?.transfersPaused ?? false,
    hasEdit: hasEdit,
  );
}

/// The [tags] that [file] has.
Map<String, Object?> _storedTagsOf(
  UploadItem? file,
  List<FieldDescriptor> tags,
) => {
  for (final tag in tags)
    tag.key: file?.detectedMetadata?.tags.valueOf(tag.key),
};

ReviewedFile _fileOf(
  ReviewItemView view, {
  required String? trackUuid,
  required bool isSending,
}) => ReviewedFile(
  shown: (itemUuid: view.itemUuid, reviewVersion: view.reviewVersion),
  name: view.displayName,
  statusText: view.statusText,
  errorText: view.errorText,
  isEditable: view.reviewable && !isSending,
  isImporting: view.inFlight,
  isDone: view.done,
  canConfirm: view.canConfirm && !isSending,
  canSkip: view.canSkip && !isSending,
  canCancel: view.canCancel && !isSending,
  offersTryAgain: view.tryAgain != null && !isSending,
  trackUuid: view.done ? trackUuid : null,
  duplicates: view.duplicates,
  conflict: view.conflict,
  canDecideDuplicates: view.canDecideDuplicates && !isSending,
  useExistingTrackUuid: isSending ? null : view.useExistingTrackUuid,
  dontImportTrackUuid: isSending ? null : view.dontImportTrackUuid,
  canGoBackToReview: view.canBackToReview && !isSending,
  canPlayTracks: view.canPlayExisting,
);

ReviewPreview _previewOf(ReviewItemView? view, PreviewState preview) {
  if (view == null) {
    return const ReviewPreview(isPlaying: false, isOn: false, message: null);
  }
  final source = StagedUploadPreview(view.itemUuid);
  final isPlaying = previewPlaying(preview, source);
  return ReviewPreview(
    isPlaying: isPlaying,
    // One that plays can be paused, also once its file was sent.
    isOn: isPlaying || view.canPreview,
    message: preview.source == source ? preview.message : null,
  );
}
