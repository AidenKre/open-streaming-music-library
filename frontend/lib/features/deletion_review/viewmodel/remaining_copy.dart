import 'package:frontend/features/deletion_review/viewmodel/reviewed_library.dart';
import 'package:frontend/models/deletion_review_text.dart';
import 'package:frontend/models/track_selection.dart';
import 'package:frontend/services/deletion/delete_jobs_manager.dart';
import 'package:frontend/services/deletion/deletion_preview.dart';
import 'package:frontend/services/duplicates/duplicates_delete_rules.dart';

/// The copy that must remain when the other one of a pair is deleted. Where
/// there is no such copy, it blocks nothing.
class RemainingCopy {
  RemainingCopy(this._copy, this._manager);

  final SelectedTrack? _copy;
  final DeleteJobsManager _manager;

  /// What the server last said of the copy. It knows of deletions that this
  /// device does not.
  PreviewedTarget? answer;

  /// Asks the server about the copy; null where there is none.
  Future<PreviewedTarget?> ask() async {
    final copy = _copy;
    if (copy == null) return null;
    final preview = await _manager.preview([
      DeletionCandidate(copy.uuid, copy.baseRevision),
    ]);
    return preview.targets.single;
  }

  /// Why the copy keeps [preview] of the other one from being confirmed; null
  /// when it does not.
  String? whyBlocks(DeletionPreview preview, ReviewedLibrary library) {
    final copy = _copy;
    if (copy == null) return null;
    final isPairChanged =
        library[copy.uuid] == null ||
        library.isAheadOf(copy.uuid, copy.baseRevision) ||
        _mayBeDeleted(copy.uuid) ||
        !(answer?.verdict.isUntouched ?? false) ||
        preview.targets.any((it) => it.verdict.isOtherThanSelected);
    if (isPairChanged) return pairChangedText;
    return answer!.verdict.hasItsFile ? null : otherCopyNoFileText;
  }

  bool _mayBeDeleted(String uuid) => _manager.jobs.value.values.any(
    (job) =>
        (job.targets.any((it) => it.uuidId == uuid) ||
            job.items.any((it) => it.uuid == uuid)) &&
        !jobFreesCopy(job, uuid),
  );
}

extension on PreviewVerdict {
  /// Whether the track is no longer the one that was selected.
  bool get isOtherThanSelected => switch (this) {
    .conflict || .alreadyDeleted || .unknownTrack => true,
    .revisionUnknown ||
    .busy ||
    .missingMaster ||
    .fileStatusUnknown ||
    .filePermissionDenied ||
    .ready => false,
  };

  /// Whether the track is as it was selected, with nothing under way on the
  /// server that may change or delete it.
  bool get isUntouched => switch (this) {
    .conflict ||
    .alreadyDeleted ||
    .unknownTrack ||
    .revisionUnknown ||
    .busy => false,
    .missingMaster ||
    .fileStatusUnknown ||
    .filePermissionDenied ||
    .ready => true,
  };

  /// False for a track whose file is missing or cannot be read.
  bool get hasItsFile => switch (this) {
    .missingMaster || .fileStatusUnknown || .filePermissionDenied => false,
    .conflict ||
    .alreadyDeleted ||
    .unknownTrack ||
    .revisionUnknown ||
    .busy ||
    .ready => true,
  };
}
