import 'package:frontend/models/upload_filter.dart';

/// What stands in place of the rows when none is under [filter].
String noUploadsText(UploadFilter filter) =>
    filter == UploadFilter.all ? 'No uploads yet.' : 'No uploads in this list.';

const uploadsUnreadableText =
    "Couldn't read the list of uploads on this device.";
