import 'package:frontend/models/activity/activity_item.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:frontend/services/uploads/uploads_overview.dart';
import 'package:frontend/services/uploads/uploads_overview_provider.dart';
import 'package:riverpod/riverpod.dart';

/// An item for each upload run that offers Cancel, then those of the counts.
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

/// The counts also cover runs that no longer offer Cancel. The ids are fixed,
/// so a closed banner also hides uploads that join its count later, until the
/// count is 0. Possible duplicates have an item of their own.
List<ActivityItem> _countItems(UploadCounts counts) {
  final attention = counts.needsAttention - counts.possibleDuplicates;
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
        endedTitle: 'No upload needs attention',
        isWork: false,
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
        endedTitle: 'No upload is ready for review',
        isWork: false,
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
    endedTitle: 'Upload of ${run.label} ended',
    isWork: true,
    progress: _progress(run),
  );
}

double? _progress(UploadRunSummary run) {
  final found = run.filesFound;
  final left = run.filesLeft;
  if (found == null || found == 0 || left == null) return null;
  return (found - left) / found;
}

/// The uploads that wait for the user to say whether they are duplicates.
final possibleDuplicatesActivityProvider = Provider<List<ActivityItem>>((ref) {
  final count = ref.watch(uploadsOverviewProvider)?.counts.possibleDuplicates;
  return [
    if (count != null && count > 0)
      ActivityItem(
        id: 'upload:duplicates',
        kind: ActivityKind.possibleDuplicates,
        severity: ActivitySeverity.warning,
        title: countText(
          count,
          '1 upload is a possible duplicate',
          'uploads are possible duplicates',
        ),
        destination: const OpenUploads(),
        endedTitle: 'No upload is a possible duplicate',
        isWork: false,
      ),
  ];
});
