import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/auth/auth.dart';
import 'package:frontend/features/auth/auth_viewmodel.dart';
import 'package:frontend/features/auth/view/auth_card.dart';
import 'package:frontend/features/auth/viewmodel/auth_questions.dart';
import 'package:frontend/models/app/confirm_prompt.dart';
import 'package:frontend/models/server_blocked_reason.dart';
import 'package:frontend/ui/common/confirm_prompt.dart';
import 'package:frontend/ui/design/panel_area.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/osml_app.dart';
import '../../../helpers/osml_themes.dart';
import '../../../helpers/render_capture.dart';
import 'auth_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _renderTests();
}

/// The windows of the checks: a phone, a tablet and a desktop.
const _windows = [Size(390, 844), Size(834, 1112), Size(1280, 800)];

const _states = <String, AuthState>{
  'starting': AuthStarting(),
  'sign_in_unreadable': AuthCredentialsUnreadable(),
  'launch_failed': AuthLaunchFailed(),
  'data_older': AuthDatabaseOlder(),
  'data_newer': AuthDatabaseNewer(),
  'resetting': AuthResetting(),
  'signing_out': AuthSigningOut(),
  'reset_incomplete': AuthResetIncomplete(
    title: 'Reset incomplete',
    message: 'Some local data could not be cleared.',
  ),
  'blocked_signed_out': AuthBlocked(ServerBlockedReason.signedOut),
  'blocked_different_server': AuthBlocked(ServerBlockedReason.differentServer),
};

const _losses = ['2 unsent uploads', '70 downloaded tracks'];

void _drop(bool isConfirmed) {}

/// The two questions before a switch, over the page they are asked from.
final _questions = <String, (AuthState, ConfirmPrompt)>{
  'question_server_switch': (
    AuthConnect(knownServers: const [], address: 'music.example.org'),
    serverSwitchQuestion('https://music.example.org', _losses, _drop),
  ),
  'question_user_switch': (
    const AuthSignIn(serverUrl: 'music.example.net', username: 'noor'),
    userSwitchQuestion('noor', _losses, _drop),
  ),
};

Future<void> _draw(
  WidgetTester tester,
  String name,
  AuthState state, {
  ConfirmPrompt? question,
}) async {
  for (final window in _windows) {
    await captureRenders(
      tester,
      page: 'auth',
      state: name,
      widths: [window.width],
      height: window.height,
      builder: (_) => ProviderScope(
        overrides: heldAuth(state, rain: true),
        child: osmlApp(osmlThemes['dark']!, const AuthPages()),
      ),
      beforeCapture: (tester) async {
        if (question != null) {
          unawaited(
            tester
                .state<NavigatorState>(find.byType(Navigator))
                .push(
                  ConfirmPromptRoute(
                    area: PanelArea(),
                    prompt: question,
                    onConfirm: () {},
                    onCancel: () {},
                  ),
                ),
          );
          await tester.pump();
          await tester.pump(const Duration(seconds: 1));
          expect(buttonCalled(question.confirmLabel), findsOneWidget);
        } else {
          expect(find.byType(AuthCard), findsOneWidget, reason: name);
        }
        expect(tester.takeException(), isNull);
        await tester.pump();
      },
    );
  }
}

void _renderTests() {
  testWidgets('the states around sign-in stand on the card, and the two switch '
      'questions over their pages', (tester) async {
    for (final MapEntry(key: name, value: state) in _states.entries) {
      await _draw(tester, name, state);
    }
    for (final MapEntry(key: name, value: (state, question))
        in _questions.entries) {
      await _draw(tester, name, state, question: question);
    }
  });
}
