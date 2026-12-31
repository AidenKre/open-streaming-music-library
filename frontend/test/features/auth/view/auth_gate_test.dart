import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/auth/auth.dart';
import 'package:frontend/services/local_reset_service.dart';
import 'package:frontend/services/session_service.dart';
import 'package:frontend/ui/session_controller.dart';

import 'auth_stage.dart';
import 'gated_app.dart';

void main() {
  _signInTests();
  _switchTests();
}

Future<void> _signIn(GatedApp app) async {
  await type(app.tester, 'Username', 'noor');
  await type(app.tester, 'Password', 'secret-password');
  await press(app.tester, 'Sign in');
  await app.tester.pumpAndSettle();
}

void _signInTests() {
  testWidgets('signing in opens the app, signing out closes it, and each '
      'session syncs the library once', (tester) async {
    final app = await GatedApp.show(tester, kind: SessionStartKind.logIn);
    expect(app.isOpen, isFalse);
    expect(find.text(signedInMarker), findsNothing);
    expect(app.service.activations, 0);

    app.thenLaunches(SessionStartKind.online);
    await _signIn(app);
    expect(app.isOpen, isTrue);
    expect(find.text(signedInMarker), findsOneWidget);
    expect(app.service.activations, 1);

    tester.element(find.byType(AuthGate)).markNeedsBuild();
    await tester.pumpAndSettle();
    app.service.blocked.value = ServerBlockedReason.signedOut;
    await tester.pumpAndSettle();
    app.service.blocked.value = ServerBlockedReason.none;
    await tester.pumpAndSettle();
    expect(app.service.activations, 1);

    app.thenLaunches(SessionStartKind.logIn);
    await app.container.read(sessionControlsProvider).logout();
    await tester.pumpAndSettle();
    expect(app.isOpen, isFalse);
    expect(find.text(signedInMarker), findsNothing);
    expect(app.service.calls, ['login noor', 'logout']);

    app.thenLaunches(SessionStartKind.online);
    await _signIn(app);
    expect(app.isOpen, isTrue);
    expect(app.service.activations, 2);
  });
}

void _switchTests() {
  testWidgets('another server asks over the connect page and resets on the '
      'confirm', (tester) async {
    final app = await GatedApp.show(
      tester,
      kind: SessionStartKind.serverAddress,
    );
    app.service.differentServer = true;
    await type(tester, 'Server address', 'https://other.example.org');
    await press(tester, 'Connect');
    await tester.pumpAndSettle();
    expect(find.text('Connect to a different server?'), findsOneWidget);
    expect(app.service.calls, isEmpty);
    await press(tester, 'Reset and connect');
    await tester.pumpAndSettle();
    expect(app.service.calls, [
      'resetForNewServer https://other.example.org',
      'reloadSession',
    ]);
    expect(find.text('Connect to a different server?'), findsNothing);
  });

  testWidgets('another user asks, and a sign-in that could not be saved is '
      'said before the app goes on', (tester) async {
    final app = await GatedApp.show(tester, kind: SessionStartKind.logIn);
    app.service
      ..outcome = const SignInNeedsUserSwitch('noor')
      ..resetFailure = LocalResetException([
        SignInNotSavedFailure(StateError('keychain'), StackTrace.empty),
      ]);
    await _signIn(app);
    expect(find.text('Sign in as noor?'), findsOneWidget);
    await press(tester, 'Remove and sign in');
    await tester.pumpAndSettle();
    expect(app.service.calls, ['login noor', 'confirmPendingSignIn']);
    expect(find.text('Could not save the sign-in on this device.'), findsOne);
    expect(app.isOpen, isFalse);
    await press(tester, 'OK');
    await tester.pumpAndSettle();
    expect(app.service.calls.last, 'reloadSession');
  });
}
