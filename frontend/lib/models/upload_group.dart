import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/upload_filter.dart';
import 'package:frontend/models/upload_item_state.dart';

/// What the Uploads list counts together: rows of one state, except where the
/// state alone does not say what the row waits for.
sealed class UploadGroup extends ValueEqual {
  const UploadGroup();

  /// The chip of the group's rows; [UploadFilter.all] = under All only.
  UploadFilter get chip;
}

final class SameStateUploads extends UploadGroup {
  const SameStateUploads(this.state);
  final UploadItemState state;

  @override
  UploadFilter get chip => state.chip;

  @override
  List<Object?> get fields => [state];
}

/// `review_ready` rows the server will refuse again: they need attention, not
/// review.
final class RefusedReviewUploads extends UploadGroup {
  const RefusedReviewUploads();

  @override
  UploadFilter get chip => UploadFilter.failed;

  @override
  List<Object?> get fields => const [];
}

/// Rows that need their bytes from this device while their run waits for its
/// folder: nothing moves until the person picks it.
final class WaitingForFolderUploads extends UploadGroup {
  const WaitingForFolderUploads();

  @override
  UploadFilter get chip => UploadFilter.waiting;

  @override
  List<Object?> get fields => const [];
}

/// `on_other_device` rows of one batch whose bytes are not on this device.
/// Whether another device is sending [batchUuid] is known only to the page.
final class OtherDeviceUploads extends UploadGroup {
  const OtherDeviceUploads(this.batchUuid);
  final String batchUuid;

  @override
  UploadFilter get chip => UploadItemState.onOtherDevice.chip;

  @override
  List<Object?> get fields => [batchUuid];
}
