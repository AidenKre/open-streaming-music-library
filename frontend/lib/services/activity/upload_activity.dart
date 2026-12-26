import 'dart:async';
import 'dart:developer' as developer;
import 'dart:math' as math;

import 'package:frontend/models/activity/activity_item.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/services/remembered_ids.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:frontend/services/uploads/upload_status_text.dart';
import 'package:frontend/services/uploads/uploads_overview.dart';
import 'package:frontend/services/uploads/uploads_overview_provider.dart';
import 'package:riverpod/riverpod.dart';

/// An item for each upload run that offers Cancel or has files over the storage
/// limit, then those of the counts. An ended run whose notice was closed before
/// the app started has none, nor has any ended run until that is read.
final uploadActivityProvider = Provider<List<ActivityItem>>((ref) {
  final closedBefore = ref.watch(_closedBeforeProvider).value;
  final overview = ref.watch(uploadsOverviewProvider);
  if (overview == null) return const [];
  final paused =
      overview.availability != UploadsAvailability.available ||
      overview.transfersPaused;
  return [
    for (final run in overview.runs)
      if (run.offersCancel || notUploadedText(run) != null)
        if (!run.nothingLeftToDo ||
            (closedBefore != null && !closedBefore.contains(_idOf(run))))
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

final _closedNoticesProvider = Provider(
  (ref) => RememberedIds(ref, 'closedUploadNotices'),
);

/// The ids of the items whose banner was closed in an earlier run of the app,
/// while their upload had files over the storage limit. One closed since is not
/// in it: its item stays in the feed until the app ends.
final _closedBeforeProvider = FutureProvider<Set<String>>((ref) async {
  try {
    return await ref.watch(_closedNoticesProvider).read();
  } on Object catch (e) {
    developer.log('${e.runtimeType}', name: 'UploadActivity');
    return const {};
  }
});

/// Keeps for the next start that the banner of an upload with files over the
/// storage limit was closed. The other items of uploads are not kept.
final uploadBannerClosedProvider = Provider<void Function(String id)>((ref) {
  Future<void> keep(String id) async {
    try {
      await ref.read(_closedNoticesProvider).add(id);
    } on Object catch (e) {
      // The notice is then shown once more after the next start.
      developer.log('${e.runtimeType}', name: 'UploadActivity');
    }
  }

  return (id) {
    if (ref.read(_overLimitIdsProvider).contains(id)) unawaited(keep(id));
  };
});

String _idOf(UploadRunSummary run) => 'upload:${run.runId}';

/// The counts also cover runs that no longer offer Cancel. Possible
/// duplicates have an item of their own.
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
        problemCount: attention,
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
/// The server may still count a refused file among those left.
double? _progress(UploadRunSummary run) {
  final found = run.filesFound;
  final overLimit = run.notSentLimit ?? 0;
  final left = run.state == UploadRunState.stoppedAtLimit
      ? run.waitingForBytes
      : run.filesLeft;
  if (found == null || left == null || run.nothingLeftToDo) return null;
  final toSend = found - overLimit;
  return toSend <= 0 ? null : (toSend - math.min(left, toSend)) / toSend;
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
