import 'package:frontend/models/app/confirm_prompt.dart';

/// Asks before a save rewrites the file of a track on the server.
ConfirmPrompt fileWritePrompt({
  required void Function() onConfirm,
  required void Function() onCancel,
}) => ConfirmPrompt(
  title: 'Update the master file on the server?',
  body:
      'The tags in 1 file on the server are rewritten. The server may also '
      'move the file.',
  warning: 'This cannot be undone.',
  confirmLabel: 'Update file',
  onConfirm: onConfirm,
  onCancel: onCancel,
);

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
