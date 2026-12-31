import 'package:frontend/models/dto/upload_dtos.dart' show UploadUsage;
import 'package:frontend/models/upload_group.dart';
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/services/uploads/ignored_files.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart'
    show UploadRunState;
import 'package:frontend/services/uploads/uploads_overview.dart';
import 'package:frontend/services/uploads/uploads_overview_provider.dart';
import 'package:riverpod/riverpod.dart';

/// What the app knows now of the uploads. The view models of the Uploads page
/// watch it alone, so that no change reaches them while the page is not drawn
/// (see `keepWhileOpen`).
typedef UploadsReading = ({
  /// Null until the uploads were read.
  UploadsOverview? overview,

  /// The rows of the list by group. Null without a sign-in.
  AsyncValue<Map<UploadGroup, int>?> counts,

  /// Whether something the list needs could not be read.
  bool isUnreadable,

  /// The states of the files that were added on this device, by their upload.
  Map<String, Map<UploadItemState, int>> runCounts,

  /// Null while unknown.
  UploadUsage? usage,

  /// By upload, where it is known.
  Map<String, int> ignoredFiles,
});

final uploadsReadingProvider = Provider.autoDispose<UploadsReading>(
  (ref) => (
    overview: ref.watch(uploadsOverviewProvider),
    counts: ref.watch(uploadStateCountsProvider),
    isUnreadable: [
      ref.watch(uploadStateCountsProvider),
      ref.watch(uploadRunCountsProvider),
    ].any((read) => read.hasError && !read.hasValue),
    runCounts: ref.watch(uploadRunCountsProvider).value ?? const {},
    usage: ref.watch(uploadUsageProvider),
    ignoredFiles: ref.watch(ignoredFilesProvider),
  ),
);

/// Whether a file of this device is being uploaded or waits for it. One that
/// waits for the person, such as for its folder, does not.
bool isUploadingIn(UploadsReading reading) {
  final runs = reading.overview?.runs ?? const [];
  final groups = reading.counts.value ?? const {};
  return runs.any((run) => run.state == UploadRunState.preparing) ||
      reading.runCounts.values.any(
        (counts) => (counts[UploadItemState.receiving] ?? 0) > 0,
      ) ||
      groups.entries.any((group) => group.value > 0 && _isSentHere(group.key));
}

bool _isSentHere(UploadGroup group) => switch (group) {
  SameStateUploads(:final state) =>
    UploadStateGroup.needsBytesHere.contains(state) &&
        UploadStateGroup.inProgress.contains(state),
  RefusedReviewUploads() ||
  WaitingForFolderUploads() ||
  OtherDeviceUploads() => false,
};
