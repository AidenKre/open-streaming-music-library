import 'package:frontend/models/app/confirm_prompt.dart';
import 'package:frontend/models/artist_merge_preview.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/models/edit_issue_text.dart';

/// Asks before a save rewrites [files] files on the server.
ConfirmPrompt fileWritePrompt({
  required int files,
  required void Function() onConfirm,
  required void Function() onCancel,
}) => ConfirmPrompt(
  title: files == 1
      ? 'Update the master file on the server?'
      : 'Update the master files on the server?',
  body:
      'The tags in ${countText(files, '1 file', 'files')} on the server are '
      'rewritten. The server may also move the '
      '${files == 1 ? 'file' : 'files'}.',
  warning: _cannotBeUndone,
  confirmLabel: files == 1 ? 'Update file' : 'Update files',
  onConfirm: onConfirm,
  onCancel: onCancel,
);

const _cannotBeUndone = 'This cannot be undone.';

/// Asks before the artist [oldName] gets the name of another one.
ConfirmPrompt mergePrompt(
  ArtistMergePreview merge, {
  required String oldName,
  required void Function() onConfirm,
  required void Function() onCancel,
}) {
  return ConfirmPrompt(
    title: mergeQuestionTitle,
    body: [
      'An artist named ${merge.intoName} already exists. Saving merges the '
          'two. ${artistMergeText(oldName, merge)}',
      if (merge.renamedAlbums.isNotEmpty)
        [
          renamedAlbumsText,
          ...merge.renamedAlbums.map(renamedAlbumText),
        ].join('\n'),
    ].join('\n\n'),
    warning: mergeCannotBeUndoneText,
    confirmLabel: 'Merge and save',
    onConfirm: onConfirm,
    onCancel: onCancel,
  );
}

/// Asks before the page is left with unsaved changes.
ConfirmPrompt discardChangesPrompt({required void Function() onConfirm}) =>
    ConfirmPrompt(
      title: 'Discard your changes?',
      body: 'What you changed on this page has not been saved.',
      confirmLabel: 'Discard',
      destructive: true,
      onConfirm: onConfirm,
      onCancel: () {},
    );

/// Shows [fileWritePrompt] and gives the answer.
Future<bool> askAboutFileWrite(PromptCommands prompts, {required int files}) =>
    askPrompt(
      prompts,
      (answer) => fileWritePrompt(
        files: files,
        onConfirm: () => answer(true),
        onCancel: () => answer(false),
      ),
    );

/// Shows [mergePrompt] and gives the answer.
Future<bool> askAboutMerge(
  PromptCommands prompts,
  ArtistMergePreview merge, {
  required String oldName,
}) => askPrompt(
  prompts,
  (answer) => mergePrompt(
    merge,
    oldName: oldName,
    onConfirm: () => answer(true),
    onCancel: () => answer(false),
  ),
);
