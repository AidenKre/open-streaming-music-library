import 'package:frontend/models/app/confirm_prompt.dart';

/// A question that ends something on this device, before its answers are
/// wired to it.
typedef AuthQuestion = ({String title, String body, String confirmLabel});

const _resetsThisDevice =
    'resets this device: the local library, downloads, queue and settings are '
    'deleted.';

/// The body of a question before a reset.
String _beforeReset(String lead, List<String> losses) => [
  '$lead The list of servers stays on this device.',
  if (losses.isNotEmpty) 'These will be lost:\n${losses.join('\n')}',
].join('\n\n');

/// Before the reset that connects to the server at [url], which is another one
/// than the library on this device belongs to.
AuthQuestion serverSwitchQuestion(String url, List<String> losses) => (
  title: 'Connect to a different server?',
  body: _beforeReset(
    'The server at $url is not the one this library belongs to. '
    'Connecting $_resetsThisDevice',
    losses,
  ),
  confirmLabel: 'Reset and connect',
);

/// Before the reset that signs [username] in over another user's data.
AuthQuestion userSwitchQuestion(String username, List<String> losses) => (
  title: 'Log in as $username?',
  body: _beforeReset(
    "This device holds another account's data. "
    'Signing in as $username $_resetsThisDevice',
    losses,
  ),
  confirmLabel: 'Remove and log in',
);

AuthQuestion reconnectQuestion(List<String> losses) => (
  title: 'Reset for this server?',
  body: _beforeReset(
    "This deletes this device's local library, downloads, queue and "
    'settings, then reconnects to the server at the saved address.',
    losses,
  ),
  confirmLabel: 'Reset and reconnect',
);

AuthQuestion disconnectQuestion(List<String> losses) => (
  title: 'Reset and disconnect?',
  body: _beforeReset(
    'This deletes the local library database, downloads, caches, '
    'queue, playback state, and saved settings on this device.',
    losses,
  ),
  confirmLabel: 'Reset and disconnect',
);

/// Before a log-out that drops [losses], the unsent work of this sign-in.
AuthQuestion logOutQuestion(List<String> losses) => (
  title: 'Log out and discard unsent changes?',
  body: [
    "This device hasn't finished sending these to the server. If you log "
        'out, this device stops trying.',
    losses.join('\n'),
    'Downloads and your library stay on this device.',
  ].join('\n\n'),
  confirmLabel: 'Log out and discard',
);

ConfirmPrompt promptFor(
  AuthQuestion question, {
  required void Function(bool confirmed) onAnswer,
}) => ConfirmPrompt(
  title: question.title,
  body: question.body,
  confirmLabel: question.confirmLabel,
  destructive: true,
  onConfirm: () => onAnswer(true),
  onCancel: () => onAnswer(false),
);
