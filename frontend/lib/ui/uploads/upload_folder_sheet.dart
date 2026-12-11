import 'package:flutter/material.dart';
import 'package:frontend/models/byte_text.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/services/uploads/upload_folder_walk.dart'
    show FolderWalkResult, archivesNotIncludedText;

/// What Add folder found, shown before anything is sent: how many
/// audio files and how much data the folder holds, the Import without review
/// switch, Upload and Cancel. It only renders and forwards.
class UploadFolderSheet extends StatelessWidget {
  const UploadFolderSheet({
    super.key,
    required this.result,
    required this.folderName,
    this.notThisUploadsFolder = false,
    required this.importWithoutReview,
    required this.onSwitch,
    required this.onUpload,
    required this.onCancel,
  });

  final FolderWalkResult result;
  final String folderName;

  /// True when Choose folder picked a folder that is not the one the waiting
  /// upload was added from: the sheet says so, and Upload starts a new upload.
  final bool notThisUploadsFolder;
  final bool importWithoutReview;
  final ValueChanged<bool> onSwitch;
  final VoidCallback onUpload;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final count = result.audioFiles.length;
    final size = formatBytes(result.bytesFound);
    final found = count == 1
        ? '1 audio file ($size) in $folderName'
        : '${formatCount(count)} audio files ($size) in $folderName';
    final other = result.otherFiles;
    final folders = result.unreadableFolders;
    final audioFiles = result.unreadableAudioFiles;
    final links = result.linksSkipped;
    final archives = result.archivesSkipped;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (notThisUploadsFolder) ...[
              const Text(
                "This isn't the folder this upload was added from. "
                "Uploading it starts a new upload, and the "
                "waiting upload stays as it is.",
                key: ValueKey('folder-sheet-not-this-uploads-folder'),
              ),
              const SizedBox(height: 4),
            ],
            Text(found, key: const ValueKey('folder-sheet-found')),
            if (folders > 0) ...[
              const SizedBox(height: 4),
              Text(
                folders == 1
                    ? "1 folder couldn't be read in full, "
                          "so not all of its files are included."
                    : "${formatCount(folders)} folders couldn't be read "
                          "in full, so not all of their "
                          "files are included.",
                key: const ValueKey('folder-sheet-unreadable-folders'),
              ),
            ],
            if (audioFiles > 0) ...[
              const SizedBox(height: 4),
              Text(
                audioFiles == 1
                    ? "1 audio file couldn't be read and is not included."
                    : "${formatCount(audioFiles)} audio files couldn't be read "
                          "and are not included.",
                key: const ValueKey('folder-sheet-unreadable-audio'),
              ),
            ],
            if (links > 0) ...[
              const SizedBox(height: 4),
              Text(
                links == 1
                    ? '1 linked folder or file is not included.'
                    : '${formatCount(links)} linked folders or files '
                          'are not included.',
                key: const ValueKey('folder-sheet-links'),
              ),
            ],
            if (archives > 0) ...[
              const SizedBox(height: 4),
              Text(
                archivesNotIncludedText(archives),
                key: const ValueKey('folder-sheet-archives'),
              ),
            ],
            if (other > 0) ...[
              const SizedBox(height: 4),
              Text(
                other == 1
                    ? '1 other file ignored'
                    : '${formatCount(other)} other files ignored',
                key: const ValueKey('folder-sheet-other'),
              ),
            ],
            const SizedBox(height: 8),
            Row(
              children: [
                Switch(
                  key: const ValueKey('folder-sheet-import-without-review'),
                  value: importWithoutReview,
                  onChanged: onSwitch,
                ),
                const SizedBox(width: 8),
                const Flexible(child: Text('Import without review')),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(onPressed: onCancel, child: const Text('Cancel')),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: onUpload,
                  child: Text(
                    notThisUploadsFolder ? 'Upload as new' : 'Upload',
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
