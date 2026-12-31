import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/auth/auth_viewmodel.dart';
import 'package:frontend/services/session_service.dart';
import 'package:frontend/ui/design/button.dart';

import '../../../helpers/app_fonts.dart';
import 'auth_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _enterTests();
  _wayTests();
  _closedTests();
}

const _server = 'https://music.example.net';
const _stores = 'This server stores your music and records what you play.';

Future<AuthStage> _signedOut(WidgetTester tester) =>
    AuthStage.show(tester, kind: SessionStartKind.logIn, serverUrl: _server);

void _enterTests() {
  testWidgets('Enter in the name goes to the password and Enter there signs '
      'in, with the refusal read out', (tester) async {
    final stage = await _signedOut(tester);
    stage.service.outcome = const SignInFailed('Wrong username or password.');
    await type(tester, 'Username', 'mira');

    await pressAction(tester, TextInputAction.next);
    expect(hasFocus(tester, 'Password'), isTrue);
    expect(stage.service.calls, isEmpty);

    await type(tester, 'Password', 'sunday-ride');
    final gate = stage.service.signInGate = Completer();
    await pressAction(tester, TextInputAction.done);
    expect(tester.widget<Button>(buttonCalled('Sign in')).isBusy, isTrue);
    gate.complete();
    await tester.pump();
    await tester.pump();

    expect(tester.widget<Button>(buttonCalled('Sign in')).isBusy, isFalse);
    expect(stage.service.calls, ['login mira']);
    expect(stage.service.passwords, ['sunday-ride']);
    expect(fieldOf(tester, 'Password').error, 'Wrong username or password.');
    expect(
      tester.getSemantics(find.text('Wrong username or password.')),
      isSemantics(isLiveRegion: true),
    );
  });

  testWidgets('Enter walks the fields of a new account and sends from the '
      'last, the password and its repetition kept apart', (tester) async {
    final stage = await _signedOut(tester);
    await press(tester, 'Create account');
    await type(tester, 'Username', 'mira');
    await pressAction(tester, TextInputAction.next);
    expect(hasFocus(tester, 'Password'), isTrue);
    await type(tester, 'Password', 'short');
    await pressAction(tester, TextInputAction.next);
    expect(hasFocus(tester, 'Confirm password'), isTrue);
    await type(tester, 'Confirm password', 'longenough1');
    await pressAction(tester, TextInputAction.done);

    expect(
      fieldOf(tester, 'Confirm password').error,
      'Use at least 8 characters for the password.',
    );
    expect(stage.service.calls, isEmpty);

    await type(tester, 'Password', 'longenough1');
    await tester.tap(editableOf('Confirm password'));
    await tester.pump();
    await pressAction(tester, TextInputAction.done);

    expect(stage.service.calls, ['register mira']);
    expect(stage.service.passwords, ['longenough1']);
  });
}

void _wayTests() {
  testWidgets('sign in leads to a new account and to another server, and says '
      'below its button what the server stores', (tester) async {
    final stage = await _signedOut(tester);
    expect(fieldOf(tester, 'Server').text, _server);
    expect(
      tester.getTopLeft(find.text(_stores)).dy,
      greaterThan(tester.getBottomLeft(buttonCalled('Sign in')).dy),
    );

    await press(tester, 'Create account');
    expect((stage.state as AuthSignIn).isCreatingAccount, isTrue);
    expect(find.text('An account on $_server.'), findsOneWidget);
    expect(find.text(_stores), findsOneWidget);

    await press(tester, 'I have an account');
    expect((stage.state as AuthSignIn).isCreatingAccount, isFalse);

    await press(tester, 'Change server');
    expect(stage.state, isA<AuthConnect>());
    expect(find.text(_stores), findsNothing);
  });
}

void _closedTests() {
  testWidgets('where no account can be created, the sentence stands in place '
      'of the form and the way back stays', (tester) async {
    final stage = await _signedOut(tester);
    await press(tester, 'Create account');
    await stage.answer(_server, signupEnabled: false);

    expect(
      find.text(
        'This server is not accepting new accounts. '
        'Ask the person who runs it.',
      ),
      findsOneWidget,
    );
    expect(fieldNamed('Username'), findsNothing);
    expect(fieldNamed('Password'), findsNothing);
    expect(buttonCalled('Create account'), findsNothing);

    await press(tester, 'I have an account');
    expect(fieldNamed('Username'), findsOneWidget);
  });
}
