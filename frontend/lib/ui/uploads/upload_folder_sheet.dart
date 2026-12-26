import 'package:flutter/material.dart';
import 'package:frontend/services/uploads/upload_folder_walk.dart'
    show FolderLeftOut, FolderWalkResult, anotherFolderText, folderFoundText;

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
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (notThisUploadsFolder) ...[
              const Text(
                anotherFolderText,
                key: ValueKey('folder-sheet-not-this-uploads-folder'),
              ),
              const SizedBox(height: 4),
            ],
            Text(
              folderFoundText(folderName, result),
              key: const ValueKey('folder-sheet-found'),
            ),
            for (final kind in FolderLeftOut.values)
              if (kind.textOf(result) case final line?) ...[
                const SizedBox(height: 4),
                Text(line, key: ValueKey('folder-sheet-${kind.name}')),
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
