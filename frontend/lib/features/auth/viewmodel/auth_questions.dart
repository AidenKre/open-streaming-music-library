import 'package:frontend/models/app/confirm_prompt.dart';
import 'package:frontend/services/session/server_name.dart';

/// What a reset deletes from this device.
const deletedByReset = [
  'the local library database',
  'downloaded tracks',
  'caches, the queue and playback state',
  'saved settings',
];

const _serversStay = 'The list of servers stays on this device.';

/// What a reset that also disconnects leaves alone on the server at
/// [serverUrl], and what it asks for afterwards.
String serverIsKept([String? serverUrl]) =>
    'Your library on ${serverNameOf(serverUrl ?? '') ?? 'the server'} is not '
    'touched. You will be asked for the server address again.';

const _resetsThisDevice =
    'resets this device: the local library, downloads, queue and settings are '
    'deleted.';

/// The body of a question before a reset.
String _beforeReset(String lead, List<String> losses) =>
    _withLosses(['$lead $_serversStay'], losses);

String _withLosses(List<String> paragraphs, List<String> losses) => [
  ...paragraphs,
  if (losses.isNotEmpty) 'These will be lost:\n${losses.join('\n')}',
].join('\n\n');

/// A question whose confirm ends something on this device.
ConfirmPrompt _question({
  required String title,
  required String body,
  required String confirmLabel,
  required PromptAnswer onAnswer,
}) => ConfirmPrompt(
  title: title,
  body: body,
  confirmLabel: confirmLabel,
  destructive: true,
  onConfirm: () => onAnswer(true),
  onCancel: () => onAnswer(false),
);

/// Before the reset that connects to the server at [url], which is another one
/// than the library on this device belongs to.
ConfirmPrompt serverSwitchQuestion(
  String url,
  List<String> losses,
  PromptAnswer onAnswer,
) => _question(
  title: 'Connect to a different server?',
  body: _beforeReset(
    'The server at $url is not the one this library belongs to. '
    'Connecting $_resetsThisDevice',
    losses,
  ),
  confirmLabel: 'Reset and connect',
  onAnswer: onAnswer,
);

/// Before the reset that signs [username] in over another user's data.
ConfirmPrompt userSwitchQuestion(
  String username,
  List<String> losses,
  PromptAnswer onAnswer,
) => _question(
  title: 'Sign in as $username?',
  body: _beforeReset(
    "This device holds another account's data. "
    'Signing in as $username $_resetsThisDevice',
    losses,
  ),
  confirmLabel: 'Remove and sign in',
  onAnswer: onAnswer,
);

ConfirmPrompt reconnectQuestion(List<String> losses, PromptAnswer onAnswer) =>
    _question(
      title: 'Reset for this server?',
      body: _beforeReset(
        "This deletes this device's local library, downloads, queue and "
        'settings, then reconnects to the server at the saved address.',
        losses,
      ),
      confirmLabel: 'Reset and reconnect',
      onAnswer: onAnswer,
    );

ConfirmPrompt disconnectQuestion(
  List<String> losses,
  PromptAnswer onAnswer, {
  String? serverUrl,
}) => _question(
  title: 'Reset and disconnect?',
  body: _withLosses([
    [
      'This deletes, on this device only:',
      for (final deleted in deletedByReset) '·  $deleted',
    ].join('\n'),
    '${serverIsKept(serverUrl)} $_serversStay',
  ], losses),
  confirmLabel: 'Reset and disconnect',
  onAnswer: onAnswer,
);

/// Before a log-out that drops [losses], the unsent work of this sign-in.
ConfirmPrompt logOutQuestion(List<String> losses, PromptAnswer onAnswer) =>
    _question(
      title: 'Log out and discard unsent changes?',
      body: [
        "This device hasn't finished sending these to the server. If you log "
            'out, this device stops trying.',
        losses.join('\n'),
        'Downloads and your library stay on this device.',
      ].join('\n\n'),
      confirmLabel: 'Log out and discard',
      onAnswer: onAnswer,
    );
