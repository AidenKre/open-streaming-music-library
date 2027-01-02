import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/ui/common/job_row.dart';

/// The sign of a file's row. Null while nothing is decided about the file, and
/// once it is cancelled.
JobStatus? uploadJobStatus(
  UploadItemState state, {
  required bool needsAttention,
}) => switch (state) {
  .imported || .expanded => .done,
  .reviewReady => needsAttention ? .incomplete : .done,
  .duplicate => .skipped,
  .failed || .rejected => .failed,
  .duplicateConflict => .incomplete,
  .sourceChanged => .incomplete,
  .needsReselect => .incomplete,
  .expired => .incomplete,
  .onOtherDevice => needsAttention ? .incomplete : null,
  .allocating ||
  .allocated ||
  .transferring ||
  .receiving ||
  .validating ||
  .reviewSubmitted ||
  .committing ||
  .cancelled ||
  .cancelling ||
  .unknown => null,
};
