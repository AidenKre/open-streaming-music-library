import 'package:frontend/features/auth/auth_viewmodel.dart';
import 'package:frontend/features/auth/view/auth_state_page.dart';
import 'package:frontend/models/condition_texts.dart';
import 'package:frontend/ui/design/button.dart';

/// Under what is deleted, on a reset that also disconnects.
const _serverIsKept =
    'Your library on the server is not touched. You will be asked for the '
    'server address again.';

/// A sign-in is stored and cannot be read.
AuthStatePage unreadableSignInPage(AuthCommands commands) => AuthStatePage(
  title: 'Sign-in not read',
  message:
      'Your sign-in could not be read. It is still on this device. Try '
      'again, or sign in again to replace it.',
  buttons: _savedSessionButtons(commands),
);

/// The launch failed, so whether a sign-in is stored is not known.
AuthStatePage launchFailedPage(AuthCommands commands) => AuthStatePage(
  title: 'Launch failed',
  message:
      "This device's saved session could not be read. Signing in again "
      'replaces any sign-in saved on this device.',
  buttons: _savedSessionButtons(commands),
);

List<Button> _savedSessionButtons(AuthCommands commands) => [
  Button(label: 'Sign in again', onTap: commands.logInAgain),
  Button(label: 'Try again', kind: .primary, onTap: commands.tryAgain),
];

AuthStatePage olderDataPage(AuthCommands commands) => AuthStatePage(
  title: 'Reset and disconnect?',
  message:
      'The data on this device comes from an older version of the app, and '
      'this version cannot open it.',
  deletionLead: 'This deletes, on this device only:',
  footnote: _serverIsKept,
  buttons: [_resetAndDisconnect(commands.reset)],
);

AuthStatePage newerDataPage(AuthCommands commands) => AuthStatePage(
  title: 'Update needed',
  message:
      'The data on this device comes from a newer version of the app. '
      'Install the newest version from TestFlight to open it.',
  deletionLead: 'A reset instead deletes, on this device only:',
  footnote: _serverIsKept,
  buttons: [_resetAndDisconnect(commands.reset)],
);

Button _resetAndDisconnect(void Function() onTap) =>
    Button(label: 'Reset and disconnect', kind: .destructive, onTap: onTap);

AuthStatePage resetIncompletePage(
  AuthResetIncomplete state,
  AuthCommands commands,
) => AuthStatePage(
  title: state.title,
  message: state.message,
  buttons: [
    Button(label: 'OK', kind: .primary, onTap: commands.acknowledgeReset),
  ],
);

/// The open app's network work waits, for the reason of [state].
AuthStatePage blockedPage(
  AuthBlocked state,
  AuthCommands commands, {
  void Function()? onBack,
}) {
  final texts = serverBlockedTexts(state.reason)!;
  final offersReset = state.answers.any(
    (answer) => switch (answer) {
      .logIn => false,
      .resetAndReconnect || .disconnect => true,
    },
  );
  return AuthStatePage(
    title: texts.title,
    message: texts.detail,
    deletionLead: offersReset ? 'A reset deletes, on this device only:' : null,
    buttons: [
      if (onBack != null) Button(label: 'Back', kind: .quiet, onTap: onBack),
      for (final answer in state.answers.reversed)
        switch (answer) {
          .logIn => Button(
            label: 'Sign in',
            kind: .primary,
            onTap: commands.logOutKeepingUnsent,
          ),
          .resetAndReconnect => Button(
            label: 'Reset and reconnect',
            kind: .destructive,
            onTap: commands.reset,
          ),
          .disconnect => _resetAndDisconnect(commands.disconnect),
        },
    ],
  );
}
