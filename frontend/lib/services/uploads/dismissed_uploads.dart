import 'dart:developer' as developer;

import 'package:frontend/services/remembered_ids.dart';
import 'package:frontend/services/uploads/upload_status_text.dart';
import 'package:frontend/services/uploads/uploads_overview.dart';
import 'package:riverpod/riverpod.dart';

/// Whether [run] can be dismissed as a whole: it ended with files over the
/// storage limit, which its entry and its notice say until then.
bool offersDismissRun(UploadRunSummary run) =>
    run.nothingLeftToDo && notUploadedText(run) != null;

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

/// [overview] without the dismissed runs. While those are not read yet, no run
/// is in it that may be one of them.
UploadsOverview watchWithoutDismissed(Ref ref, UploadsOverview overview) {
  if (!overview.runs.any(offersDismissRun)) return overview;
  final dismissed = ref.watch(dismissedUploadsProvider).value;
  return UploadsOverview(
    availability: overview.availability,
    counts: overview.counts,
    runs: [
      for (final run in overview.runs)
        if (!offersDismissRun(run) ||
            (dismissed != null && !dismissed.contains(run.runId)))
          run,
    ],
    otherBatches: overview.otherBatches,
    otherDeviceSending: overview.otherDeviceSending,
    transfersPaused: overview.transfersPaused,
  );
}
