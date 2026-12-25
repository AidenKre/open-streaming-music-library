import 'package:frontend/models/activity/activity_item.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:frontend/services/uploads/upload_status_text.dart';
import 'package:frontend/services/uploads/uploads_overview.dart';
import 'package:frontend/services/uploads/uploads_overview_provider.dart';
import 'package:riverpod/riverpod.dart';

/// An item for each upload run that offers Cancel or has files over the storage
/// limit, then those of the counts.
final uploadActivityProvider = Provider<List<ActivityItem>>((ref) {
  final overview = ref.watch(uploadsOverviewProvider);
  if (overview == null) return const [];
  final paused =
      overview.availability != UploadsAvailability.available ||
      overview.transfersPaused;
  return [
    for (final run in overview.runs)
      if (run.offersCancel || notUploadedText(run) != null)
        _itemFor(run, paused: paused),
    ..._countItems(overview.counts),
  ];
});

/// The item of a run with files over the storage limit leaves with its run:
/// "ended" alone would hide that they were not uploaded.
final uploadWithdrawnIdsProvider = Provider<Set<String>>((ref) {
  final reported = {
    for (final item in ref.watch(uploadActivityProvider)) item.id,
  };
  return ref.watch(_overLimitIdsProvider).difference(reported);
});

/// The ids of the items whose run has files over the storage limit, or had when
/// it was last there.
class _OverLimitIds extends Notifier<Set<String>> {
  @override
  Set<String> build() {
    final runs = ref.watch(uploadsOverviewProvider)?.runs ?? const [];
    return {
      ...?stateOrNull?.difference({for (final run in runs) _idOf(run)}),
      for (final run in runs)
        if (notUploadedText(run) != null) _idOf(run),
    };
  }
}

final _overLimitIdsProvider = NotifierProvider<_OverLimitIds, Set<String>>(
  _OverLimitIds.new,
);

String _idOf(UploadRunSummary run) => 'upload:${run.runId}';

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
  final notUploaded = notUploadedText(run);
  final endedTitle = 'Upload of ${run.label} ended';
  final title = needsFolder
      ? 'Choose the folder again for ${run.label}'
      : run.nothingLeftToDo
      ? endedTitle
      : paused
      ? 'Upload paused: ${run.label}'
      : 'Uploading ${run.label}';
  return ActivityItem(
    id: _idOf(run),
    kind: ActivityKind.upload,
    severity: needsFolder || notUploaded != null
        ? ActivitySeverity.warning
        : ActivitySeverity.info,
    title: title,
    detail: notUploaded,
    destination: const OpenUploads(),
    endedTitle: endedTitle,
    isWork: true,
    progress: _progress(run),
  );
}

/// The share sent of the files that will be: those over the storage limit are
/// left out. A stopped run prepares no more: only its waiting files are left.
double? _progress(UploadRunSummary run) {
  final found = run.filesFound;
  final overLimit = run.notSentLimit ?? 0;
  final left = run.state == UploadRunState.stoppedAtLimit
      ? run.waitingForBytes
      : run.filesLeft;
  if (found == null || left == null || run.nothingLeftToDo) return null;
  final toSend = found - overLimit;
  return toSend <= 0 ? null : (toSend - left) / toSend;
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
