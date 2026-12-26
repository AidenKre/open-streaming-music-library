import 'package:frontend/models/count_text.dart';
import 'package:frontend/models/uploads_notice.dart';
import 'package:frontend/services/uploads/upload_status_text.dart';
import 'package:frontend/services/uploads/upload_types.dart';

/// When the folder of an upload's file could not be opened.
const folderNotOpenedText = "The file's folder couldn't be opened.";

/// How many left-out files a notice lists by name.
const _namedFiles = 20;

/// What was not added of what the person picked: the files named in
/// [unreadable], then [leftOut]. Null when all of it was added.
UploadsNotice? leftOutNotice({
  List<String> unreadable = const [],
  List<LeftOutFile> leftOut = const [],
}) {
  final files = [
    for (final name in unreadable) LeftOutFile(name, LeftOutReason.unreadable),
    ...leftOut,
  ];
  if (files.isEmpty) return null;
  final more = files.length - _namedFiles;
  return UploadsNotice(
    '${countText(files.length, '1 file was', 'files were')} left out',
    [
      for (final file in files.take(_namedFiles))
        '${file.displayName}: ${leftOutReasonText(file.reason)}',
      if (more > 0) moreLeftOutText(more),
    ],
  );
}

/// What to say of an action on an upload that threw [error]. [unavailableText]
/// is why the page's network actions are off, null when they are on.
UploadsNotice uploadFailureNotice(
  Object error, {
  required String? unavailableText,
}) => UploadsNotice(switch (error) {
  UploadsUnavailable() =>
    unavailableText ?? "Uploads aren't available right now",
  UploadIntentMissing() => reviewItemNotHereText,
  _ => reviewActionFailedText(error),
});
