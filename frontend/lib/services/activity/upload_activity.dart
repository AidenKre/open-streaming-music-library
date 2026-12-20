import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/models/activity/activity_item.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:frontend/services/uploads/uploads_overview.dart';
import 'package:frontend/services/uploads/uploads_overview_provider.dart';

/// One item per upload run that offers Cancel
/// (`UploadRunSummary.offersCancel`), read from `uploadsOverviewProvider`;
/// none while that is null.
///
/// - id `upload:<runId>`, destination `OpenUploads`.
/// - A run waiting for its folder: warning,
///   "Choose the folder again for <label>".
/// - Otherwise info: "Uploading <label>", or "Upload paused: <label>" while
///   the overview is not `available` or its transfers are paused.
/// - Progress: (filesFound - filesLeft) / filesFound; null while either is
///   unknown or filesFound is 0.
final uploadActivityProvider = Provider<List<ActivityItem>>((ref) {
  final overview = ref.watch(uploadsOverviewProvider);
  if (overview == null) return const [];
  final paused =
      overview.availability != UploadsAvailability.available ||
      overview.transfersPaused;
  return [
    for (final run in overview.runs)
      if (run.offersCancel) _itemFor(run, paused: paused),
  ];
});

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
