import 'package:frontend/models/upload_filter.dart';

/// Every item state an upload can be in, by hand, with the chip it is under by
/// its state alone; [UploadFilter.all] = under All only.
const chipOfState = {
  'transferring': UploadFilter.uploading,
  'receiving': UploadFilter.uploading,
  'validating': UploadFilter.uploading,
  'committing': UploadFilter.uploading,
  'review_submitted': UploadFilter.uploading,
  'allocating': UploadFilter.waiting,
  'allocated': UploadFilter.waiting,
  'on_other_device': UploadFilter.waiting,
  'review_ready': UploadFilter.toReview,
  'duplicate_conflict': UploadFilter.toReview,
  'failed': UploadFilter.failed,
  'rejected': UploadFilter.failed,
  'source_changed': UploadFilter.failed,
  'needs_reselect': UploadFilter.failed,
  'imported': UploadFilter.done,
  'duplicate': UploadFilter.done,
  'expanded': UploadFilter.done,
  'expired': UploadFilter.failed,
  'cancelled': UploadFilter.all,
  'cancelling': UploadFilter.all,
};
