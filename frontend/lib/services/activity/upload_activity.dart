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
/// limit, then those of the counts. An ended run has none when its notice was
/// closed before the app started and no more files were refused since, nor has
/// any ended run until the closed notices are read.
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
            (closedBefore != null &&
                (run.notSentLimit ?? 0) > (closedBefore[_idOf(run)] ?? 0)))
          _itemFor(run, paused: paused),
    ..._countItems(
      overview.counts,
      reviewStaysClosed: ref.watch(_reviewNoticeProvider).closedAt != null,
    ),
  ];
});

const _reviewId = 'upload:review';

/// How the notice of the uploads to review stands: the number above which it
/// comes back, null while it is open, and whether it has come back during the
/// upload that runs now.
typedef _ReviewNoticeState = ({int? closedAt, bool hasComeBack});

/// The closed notice comes back when there are more than when it was closed,
/// and only once while an upload runs, which raises the number file by file:
/// what comes after that is told when the upload has ended. The number falls
/// with the files, but not for one being imported: a refused import gives it
/// back.
class _ReviewNotice extends Notifier<_ReviewNoticeState> {
  @override
  _ReviewNoticeState build() {
    final before = stateOrNull ?? (closedAt: null, hasComeBack: false);
    final overview = ref.watch(uploadsOverviewProvider);
    if (overview == null) return before;
    final isUploading = _isUploading(overview);
    final closedAt = before.closedAt;
    final hasComeBack = before.hasComeBack && isUploading;
    if (closedAt == null) return (closedAt: null, hasComeBack: hasComeBack);
    final UploadCounts(:readyForReview, :importing) = overview.counts;
    if (readyForReview > closedAt && !hasComeBack) {
      return (closedAt: null, hasComeBack: isUploading);
    }
    return (
      closedAt: math.min(closedAt, readyForReview + importing),
      hasComeBack: hasComeBack,
    );
  }

  /// Files that only the person can move, as one to be picked again, are left
  /// out: they can stay for days.
  static bool _isUploading(UploadsOverview overview) =>
      overview.counts.inProgress > 0 ||
      overview.runs.any((run) => run.state == UploadRunState.preparing);

  void close() => state = (
    closedAt: ref.read(uploadsOverviewProvider)?.counts.readyForReview,
    hasComeBack: state.hasComeBack,
  );
}

final _reviewNoticeProvider =
    NotifierProvider<_ReviewNotice, _ReviewNoticeState>(_ReviewNotice.new);

/// The item of a run with files over the storage limit leaves with its run:
/// "ended" alone would hide that they were not uploaded.
final uploadWithdrawnIdsProvider = Provider<Set<String>>((ref) {
  final reported = {
    for (final item in ref.watch(uploadActivityProvider)) item.id,
  };
  return {...ref.watch(_overLimitProvider).keys}.difference(reported);
});

/// How many files over the storage limit the run of each item has, or had when
/// it was last there. An item whose run has none is not in it.
class _OverLimit extends Notifier<Map<String, int>> {
  @override
  Map<String, int> build() {
    final runs = ref.watch(uploadsOverviewProvider)?.runs ?? const [];
    final listed = {for (final run in runs) _idOf(run)};
    return {
      for (final MapEntry(:key, :value) in (stateOrNull ?? const {}).entries)
        if (!listed.contains(key)) key: value,
      for (final run in runs)
        if (_overLimitOf(run) case final files?) _idOf(run): files,
    };
  }
}

final _overLimitProvider = NotifierProvider<_OverLimit, Map<String, int>>(
  _OverLimit.new,
);

int? _overLimitOf(UploadRunSummary run) =>
    notUploadedText(run) == null ? null : run.notSentLimit;

final _closedNoticesProvider = Provider(
  (ref) => RememberedIds(ref, 'closedUploadNotices'),
);

/// The items whose banner was closed in an earlier run of the app, each with
/// the most files over the storage limit its upload had then. One closed since
/// is not in it: its item stays in the feed until the app ends.
final _closedBeforeProvider = FutureProvider<Map<String, int>>((ref) async {
  try {
    return _closedCounts(await ref.watch(_closedNoticesProvider).read());
  } on Object catch (e) {
    developer.log('${e.runtimeType}', name: 'UploadActivity');
    return const {};
  }
});

String _closedNotice(String id, int files) => '$files $id';

/// Reads what [_closedNotice] wrote; an entry without a number is ignored.
Map<String, int> _closedCounts(Set<String> notices) {
  final counts = <String, int>{};
  for (final notice in notices) {
    final end = notice.indexOf(' ');
    if (end < 0) continue;
    final files = int.parse(notice.substring(0, end));
    final id = notice.substring(end + 1);
    counts[id] = math.max(files, counts[id] ?? 0);
  }
  return counts;
}

/// Keeps for the next start that the banner of an upload with files over the
/// storage limit was closed, and until the app ends that of the uploads to
/// review. The other items of uploads are not kept.
final uploadBannerClosedProvider = Provider<void Function(String id)>((ref) {
  Future<void> keep(String notice) async {
    try {
      await ref.read(_closedNoticesProvider).add(notice);
    } on Object catch (e) {
      // The notice is then shown once more after the next start.
      developer.log('${e.runtimeType}', name: 'UploadActivity');
    }
  }

  return (id) {
    if (id == _reviewId) ref.read(_reviewNoticeProvider.notifier).close();
    final files = ref.read(_overLimitProvider)[id];
    if (files != null) unawaited(keep(_closedNotice(id, files)));
  };
});

String _idOf(UploadRunSummary run) => 'upload:${run.runId}';

/// The counts also cover runs that no longer offer Cancel. Possible
/// duplicates have an item of their own. Files whose bytes another device has
/// are left out: offline the app cannot tell whether they are being sent.
List<ActivityItem> _countItems(
  UploadCounts counts, {
  required bool reviewStaysClosed,
}) {
  final attention =
      counts.needsAttention - counts.possibleDuplicates - counts.onOtherDevice;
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
        count: attention,
      ),
    if (review > 0)
      ActivityItem(
        id: _reviewId,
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
        count: review,
        staysClosed: reviewStaysClosed,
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
    count: _overLimitOf(run),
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
        count: count,
      ),
  ];
});
