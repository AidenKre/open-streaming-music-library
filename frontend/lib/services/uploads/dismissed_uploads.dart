import 'dart:developer' as developer;

import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/services/remembered_ids.dart';
import 'package:frontend/services/uploads/upload_run_store.dart';
import 'package:frontend/services/uploads/upload_status_text.dart';
import 'package:frontend/services/uploads/uploads_overview.dart';
import 'package:riverpod/riverpod.dart';

/// Whether [run] can be dismissed as a whole: it ended with files over the
/// storage limit, which its entry and its notice say until then. Not while
/// files of it are to be reviewed, as only its entry offers all of them.
bool offersDismissRun(UploadRunSummary run) =>
    _endedOverLimit(run) && !run.zipMayAwaitReview;

/// [offersDismissRun] by this device's rows alone, without the server's tally.
bool _endedOverLimit(UploadRunSummary run) =>
    run.nothingLeftToDo &&
    !run.hasFilesToReview &&
    notUploadedText(run) != null;

/// The ids of the upload runs the person dismissed, kept on this device.
class DismissedUploads extends AsyncNotifier<Set<String>> {
  RememberedIds get _ids => RememberedIds(ref, 'dismissedUploads');

  @override
  Future<Set<String>> build() async {
    try {
      return await _ids.read();
    } on Object catch (e) {
      // Those dismissed earlier are then shown once more.
      developer.log('${e.runtimeType}', name: 'DismissedUploads');
      return const {};
    }
  }

  /// Throws when it was not saved; the run then stays.
  Future<void> dismiss(String runId) async {
    await _ids.add(runId);
    if (ref.mounted) state = AsyncData({...?state.value, runId});
  }
}

final dismissedUploadsProvider =
    AsyncNotifierProvider<DismissedUploads, Set<String>>(DismissedUploads.new);

/// Those of [runs] that were not dismissed. While the dismissals are not read
/// yet, no run is among them that may be one of those. [counts]: the files of
/// each run by state.
List<UploadRun> watchNotDismissed(
  Ref ref,
  List<UploadRun> runs,
  Map<String, Map<UploadItemState, int>>? counts,
) {
  // Without the server's tally: a run dismissed before stays away.
  bool canBeDismissed(UploadRun run) =>
      _endedOverLimit(UploadRunSummary(run, counts?[run.runId] ?? const {}));
  if (!runs.any(canBeDismissed)) return runs;
  final dismissed = ref.watch(dismissedUploadsProvider).value;
  return [
    for (final run in runs)
      if (!canBeDismissed(run) ||
          (dismissed != null && !dismissed.contains(run.runId)))
        run,
  ];
}
