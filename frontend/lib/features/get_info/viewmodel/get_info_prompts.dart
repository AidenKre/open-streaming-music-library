import 'dart:async';

import 'package:frontend/models/app/confirm_prompt.dart';
import 'package:frontend/models/artist_merge_preview.dart';
import 'package:frontend/models/count_text.dart';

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
  final into = merge.intoName;
  final changed = countText(merge.changedTracks, '1 track', 'tracks');
  final moved = [
    if (merge.movedAlbums > 0)
      countText(merge.movedAlbums, '1 album', 'albums'),
    if (merge.movedSingles > 0)
      countText(merge.movedSingles, '1 single', 'singles'),
  ];
  final moves = moved.isEmpty
      ? ''
      : ' and moves ${moved.join(' and ')} to $into';
  final afterwards = formatCount(merge.tracksAfterwards);
  final renamed = [
    for (final album in merge.renamedAlbums)
      '“${album.oldName}” becomes “${album.newName}”.',
  ];
  return ConfirmPrompt(
    title: 'Merge two artists?',
    body: [
      'An artist named $into already exists. Saving merges the two$moves. The '
          'name changes on $changed, and $into then has $afterwards. $oldName '
          'is no longer listed.',
      if (renamed.isNotEmpty)
        [
          'Albums that both have are kept, not combined. These get another '
              'name:',
          ...renamed,
        ].join('\n'),
    ].join('\n\n'),
    warning: "A merge can't be undone.",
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
    _answerTo(
      prompts,
      (yes, no) => fileWritePrompt(files: files, onConfirm: yes, onCancel: no),
    );

/// Shows [mergePrompt] and gives the answer.
Future<bool> askAboutMerge(
  PromptCommands prompts,
  ArtistMergePreview merge, {
  required String oldName,
}) => _answerTo(
  prompts,
  (yes, no) =>
      mergePrompt(merge, oldName: oldName, onConfirm: yes, onCancel: no),
);

Future<bool> _answerTo(
  PromptCommands prompts,
  ConfirmPrompt Function(void Function() yes, void Function() no) promptOf,
) {
  final answer = Completer<bool>();
  prompts.publish(
    promptOf(() => answer.complete(true), () => answer.complete(false)),
  );
  return answer.future;
}
