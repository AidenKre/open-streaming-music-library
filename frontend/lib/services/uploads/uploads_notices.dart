import 'package:frontend/models/count_text.dart';
import 'package:frontend/models/uploads_notice.dart';
import 'package:frontend/services/uploads/upload_folder_walk.dart';
import 'package:frontend/services/uploads/upload_status_text.dart';
import 'package:frontend/services/uploads/upload_types.dart';
import 'package:path/path.dart' as p;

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

/// That the folder [name], walked as [walk], gave no audio file: it holds
/// none, or what it holds could not be read.
UploadsNotice noReadableAudioNotice(String name, FolderWalkResult walk) =>
    UploadsNotice(
      walk.unreadablePaths.isEmpty && walk.unreadableFolders == 0
          ? noAudioFilesText(
              name,
              zipFiles: walk.zipFilesSkipped,
              archives: walk.archivesSkipped,
            )
          : folderUnreadableText(name),
    );

/// What could not be read of the folder of a continued upload, as [walk] found
/// it. Null when all of it could be.
UploadsNotice? unreadableNotice(FolderWalkResult walk) {
  final files = leftOutNotice(
    unreadable: [for (final path in walk.unreadablePaths) p.basename(path)],
  );
  final folders = FolderLeftOut.unreadableFolders.textOf(walk);
  if (folders == null) return files;
  if (files == null) return UploadsNotice(folders);
  return UploadsNotice(files.title, [...files.lines, folders]);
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
