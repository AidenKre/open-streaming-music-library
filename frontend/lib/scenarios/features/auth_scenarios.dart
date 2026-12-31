import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/auth/auth.dart';
import 'package:frontend/features/auth/auth_viewmodel.dart';
import 'package:frontend/models/app/confirm_prompt.dart';
import 'package:frontend/scenarios/fakes/auth_fakes.dart';
import 'package:frontend/scenarios/scenario.dart';
import 'package:frontend/services/session_service.dart';
import 'package:frontend/ui/shell/destination_switch.dart';

/// The pages before the app is open with their real view model.
///
/// - `auth_connect`: two servers used before, a refused address, and the
///   sign-in page of another.
/// - `auth_answered`: a typed address whose server answered.
/// - `auth_sign_in`: a refused password, and the page for a new account.
/// - `auth_create_account`: two passwords that differ.
/// - `auth_closed`: a server that accepts no new accounts.
/// - `auth_unreadable`: a stored sign-in that cannot be read, and signing in
///   again.
/// - `auth_signed_out`: an open app that the server signed out, and Sign in.
/// - `auth_other_server`: an open app in front of another server, its reset,
///   and that reset only partly done.
List<Scenario> authScenarios() => const [
  Scenario(name: 'auth_connect', open: _connect),
  Scenario(name: 'auth_answered', open: _answered),
  Scenario(name: 'auth_sign_in', open: _signIn),
  Scenario(name: 'auth_create_account', open: _createAccount),
  Scenario(name: 'auth_closed', open: _closed),
  Scenario(name: 'auth_unreadable', open: _unreadable),
  Scenario(name: 'auth_signed_out', open: _signedOutWhileOpen),
  Scenario(name: 'auth_other_server', open: _otherServer),
];

/// The pages over [session], and the steps that [stepsOf] makes with what the
/// view model commands.
ScenarioScreen _screen(
  ScenarioSessionService session,
  List<ScenarioStep> Function(_Pages pages) stepsOf,
) {
  final pages = _Pages();
  return ScenarioScreen(
    home: const AuthPages(),
    overrides: authOverrides(session),
    opener: (context, ref) {
      pages.ref = ref;
      return SwitchOpener(context, ref);
    },
    steps: stepsOf(pages),
  );
}

class _Pages {
  late final WidgetRef ref;

  ScenarioStep step(
    String label, {
    required String action,
    required Future<void> Function(AuthCommands commands) press,
  }) => ScenarioStep(
    label: label,
    action: action,
    run: () => press(ref.read(authCommandsProvider)),
  );
}

ScenarioScreen _connect() => _screen(
  ScenarioSessionService(),
  (pages) => [
    const ScenarioStep(label: 'First start', action: 'open'),
    pages.step(
      'Refused',
      action: 'connect over http',
      press: (commands) => commands.connect('http://music.example.com'),
    ),
    pages.step(
      'Sign in',
      action: 'connect',
      press: (commands) => commands.connect(scenarioServer),
    ),
  ],
);

ScenarioScreen _answered() => _screen(
  ScenarioSessionService(
    start: const SessionStart(
      SessionStartKind.serverAddress,
      serverUrl: scenarioServer,
    ),
  ),
  (pages) => [
    pages.step(
      'Answered',
      action: 'type the address',
      press: (commands) async {
        commands.typeAddress(scenarioServer);
        // The view model asks the server once the typing has paused.
        await Future<void>.delayed(const Duration(seconds: 1));
      },
    ),
  ],
);

const _signedOut = SessionStart(
  SessionStartKind.logIn,
  serverUrl: scenarioServer,
);

ScenarioScreen _signIn() => _screen(
  ScenarioSessionService(start: _signedOut),
  (pages) => [
    const ScenarioStep(label: 'Sign in', action: 'open'),
    pages.step(
      'Wrong password',
      action: 'press Sign in',
      press: (commands) => commands.signIn('mira', 'sunday-ride'),
    ),
    pages.step(
      'New account',
      action: 'press Create account',
      press: (commands) async => commands.pressCreateAccount(),
    ),
  ],
);

ScenarioScreen _createAccount() => _screen(
  ScenarioSessionService(start: _signedOut),
  (pages) => [
    pages.step(
      'New account',
      action: 'press Create account',
      press: (commands) async => commands.pressCreateAccount(),
    ),
    pages.step(
      'Passwords differ',
      action: 'press Create account with two passwords',
      press: (commands) =>
          commands.register('mira', 'sunday-ride', 'sunday-drive'),
    ),
  ],
);

ScenarioScreen _closed() => _screen(
  ScenarioSessionService(start: _signedOut, isAcceptingAccounts: false),
  (pages) => [
    pages.step(
      'No new accounts',
      action: 'press Create account',
      press: (commands) async => commands.pressCreateAccount(),
    ),
  ],
);

ScenarioScreen _unreadable() => _screen(
  ScenarioSessionService(
    start: const SessionStart(
      SessionStartKind.credentialsUnavailable,
      serverUrl: scenarioServer,
    ),
  ),
  (pages) => [
    const ScenarioStep(label: 'Not read', action: 'open'),
    pages.step(
      'Sign in',
      action: 'press Sign in again',
      press: (commands) => commands.logInAgain(),
    ),
  ],
);

const _online = SessionStart(
  SessionStartKind.online,
  serverUrl: scenarioServer,
);

ScenarioScreen _signedOutWhileOpen() => _screen(
  ScenarioSessionService(start: _online, blocked: .signedOut),
  (pages) => [
    const ScenarioStep(label: 'Signed out', action: 'open'),
    pages.step(
      'Sign in',
      action: 'press Sign in',
      press: (commands) => commands.logOutKeepingUnsent(),
    ),
  ],
);

ScenarioScreen _otherServer() => _screen(
  ScenarioSessionService(
    start: _online,
    blocked: .differentServer,
    isResetPartial: true,
  ),
  (pages) => [
    const ScenarioStep(label: 'Different server', action: 'open'),
    pages.step(
      'Question',
      action: 'press Reset and reconnect',
      // The command ends only when its question is answered.
      press: (commands) async => unawaited(commands.reset()),
    ),
    ScenarioStep(
      label: 'Reset incomplete',
      action: 'confirm',
      run: () async {
        final question = pages.ref.read(activePromptProvider)!;
        pages.ref.read(promptCommandsProvider).confirm(question);
      },
    ),
  ],
);
