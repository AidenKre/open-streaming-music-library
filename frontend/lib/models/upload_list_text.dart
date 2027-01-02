import 'package:frontend/models/upload_filter.dart';

/// What stands in place of the rows when none is under [filter].
String noUploadsText(UploadFilter filter) =>
    filter == UploadFilter.all ? 'No uploads yet.' : 'No uploads in this list.';

const uploadsUnreadableText =
    "Couldn't read the list of uploads on this device.";

const uploadRowsUnreadableText = "Couldn't read these uploads.";

/// What the chip of [filter] reads before its count.
String uploadFilterLabel(UploadFilter filter) => switch (filter) {
  .all => 'All',
  .uploading => 'Uploading',
  .waiting => 'Waiting',
  .toReview => 'To review',
  .failed => 'Failed',
  .done => 'Done',
};

/// An app that the system has stopped uploads nothing.
const keepAppOpenText = 'Keep the app open while files upload.';

/// Why 'Add folder' is off on a phone, on a tablet and in a browser.
const foldersOnComputerText =
    'Folders can only be added in the app on a computer.';
