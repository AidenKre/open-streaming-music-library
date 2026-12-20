import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/models/activity/activity_item.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:frontend/services/uploads/uploads_overview.dart';
import 'package:frontend/services/uploads/uploads_overview_provider.dart';

/// The upload items, read from `uploadsOverviewProvider`; none while that is
/// null. All go to `OpenUploads`.
///
/// First one item per upload run that offers Cancel
/// (`UploadRunSummary.offersCancel`):
///
/// - id `upload:<runId>`.
/// - A run waiting for its folder: warning,
///   "Choose the folder again for <label>".
/// - Otherwise info: "Uploading <label>", or "Upload paused: <label>" while
///   the overview is not `available` or its transfers are paused.
/// - Progress: (filesFound - filesLeft) / filesFound; null while either is
///   unknown or filesFound is 0.
///
/// Then at most two items from the overview's counts, which also cover runs
/// that no longer offer Cancel, both with no progress:
///
/// - id `upload:attention`, error,
///   "1 upload needs attention" / "3 uploads need attention".
/// - id `upload:review`, info,
///   "1 upload ready for review" / "3 uploads ready for review".
///
/// These two ids are fixed, so closing a banner also hides it for any upload
/// that joins the count later, until the count is 0. This is the intended
/// behaviour.
final uploadActivityProvider = Provider<List<ActivityItem>>((ref) {
  final overview = ref.watch(uploadsOverviewProvider);
  if (overview == null) return const [];
  final paused =
      overview.availability != UploadsAvailability.available ||
      overview.transfersPaused;
  return [
    for (final run in overview.runs)
      if (run.offersCancel) _itemFor(run, paused: paused),
    ..._countItems(overview.counts),
  ];
});

List<ActivityItem> _countItems(UploadCounts counts) {
  final attention = counts.needsAttention;
  final review = counts.readyForReview;
  return [
    if (attention > 0)
      ActivityItem(
        id: 'upload:attention',
        kind: ActivityKind.upload,
        severity: ActivitySeverity.error,
        title: countText(
          attention,
          '1 upload needs attention',
          'uploads need attention',
        ),
        destination: const OpenUploads(),
      ),
    if (review > 0)
      ActivityItem(
        id: 'upload:review',
        kind: ActivityKind.upload,
        severity: ActivitySeverity.info,
        title: countText(
          review,
          '1 upload ready for review',
          'uploads ready for review',
        ),
        destination: const OpenUploads(),
      ),
  ];
}

ActivityItem _itemFor(UploadRunSummary run, {required bool paused}) {
  final needsFolder = run.state == UploadRunState.needsFolder;
  final title = needsFolder
      ? 'Choose the folder again for ${run.label}'
      : paused
      ? 'Upload paused: ${run.label}'
      : 'Uploading ${run.label}';
  return ActivityItem(
    id: 'upload:${run.runId}',
    kind: ActivityKind.upload,
    severity: needsFolder ? ActivitySeverity.warning : ActivitySeverity.info,
    title: title,
    destination: const OpenUploads(),
    progress: _progress(run),
  );
}

double? _progress(UploadRunSummary run) {
  final found = run.filesFound;
  final left = run.filesLeft;
  if (found == null || found == 0 || left == null) return null;
  return (found - left) / found;
}
