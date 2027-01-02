import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/auth/auth_viewmodel.dart';
import 'package:frontend/services/download/track_downloader.dart'
    show DownloadsLeftByReset, downloadsLeftByResetMessage;
import 'package:frontend/services/download_manager.dart';
import 'package:frontend/services/local_reset_service.dart';
import 'package:frontend/services/session_service.dart';

import 'auth_harness.dart';

LocalResetFailure _wipe(Object error) =>
    LocalResetFailure(DownloadManager, error, StackTrace.empty);

LocalResetFailure _stop() => LocalResetFailure.quiesce(
  'history',
  StateError('in flight'),
  StackTrace.empty,
);

void main() {
  setUp(storedPreferences);
  _outcomeTests();
  _blockedTests();
}

/// Disconnects a live session, whose reset ends with [failure].
Future<AuthHarness> _disconnected(LocalResetException? failure) async {
  final auth = await AuthHarness.live();
  auth.service.resetFailure = failure;
  final done = auth.commands.disconnect();
  auth.confirm(await auth.question());
  await done;
  return auth;
}

void _outcomeTests() {
  group('a finished reset', () {
    test('that failed only to stop something reloads at once', () async {
      final auth = await _disconnected(LocalResetException([_stop()]));
      expect(auth.state, isA<AuthConnect>());
      expect(auth.service.reloads, 1);
    });

    final partly = <String, (List<LocalResetFailure>, String, String)>{
      'a failed wipe': (
        [_wipe(StateError('secret path'))],
        'Reset incomplete',
        'Some local data could not be cleared.',
      ),
      'downloads left outside the folder': (
        [_wipe(const DownloadsLeftByReset(2))],
        'Reset incomplete',
        downloadsLeftByResetMessage,
      ),
      'a failed wipe and a sign-in that was not saved': (
        [
          _wipe(StateError('wipe')),
          SignInNotSavedFailure(StateError('keychain'), StackTrace.empty),
        ],
        'Reset incomplete',
        'Some local data could not be cleared.',
      ),
      'a reset mark that could not be cleared': (
        [
          LocalResetFailure(
            LocalResetService,
            StateError('mark'),
            StackTrace.empty,
            kind: ResetFailureKind.marker,
          ),
        ],
        'Reset incomplete',
        'Some local data could not be cleared.',
      ),
      'downloads left and another failure': (
        [_wipe(const DownloadsLeftByReset(2)), _wipe(StateError('wipe'))],
        'Reset incomplete',
        'Some local data could not be cleared.',
      ),
      'a sign-in that was not saved': (
        [
          _stop(),
          SignInNotSavedFailure(StateError('keychain'), StackTrace.empty),
        ],
        'Sign-in not saved',
        'Could not save the sign-in on this device.',
      ),
    };
    for (final MapEntry(key: name, value: (failures, title, message))
        in partly.entries) {
      test('after $name waits until it is read', () async {
        final auth = await _disconnected(LocalResetException(failures));
        expect(auth.state, AuthResetIncomplete(title: title, message: message));
        expect(auth.service.reloads, 0);
        await auth.commands.logOut();
        await auth.commands.disconnect();
        expect(auth.openQuestion, isNull);
        await auth.commands.acknowledgeReset();
        expect(auth.service.reloads, 1);
        expect(auth.state, isA<AuthConnect>());
      });
    }

    test('that threw is shown as incomplete', () async {
      final auth = await AuthHarness.live();
      auth.service.resetThrows = StateError('disk I/O error');
      final done = auth.commands.disconnect();
      auth.confirm(await auth.question());
      await done;
      expect(
        auth.state,
        const AuthResetIncomplete(
          title: 'Reset incomplete',
          message: 'Some local data could not be cleared.',
        ),
      );
    });
  });
}

void _blockedTests() {
  group('a blocked session', () {
    test('follows the session, and offers Log in when signed out, or a reset '
        'or Disconnect for another server', () async {
      final auth = await AuthHarness.live();
      auth.service.blocked.value = ServerBlockedReason.signedOut;
      expect(auth.state, const AuthBlocked(ServerBlockedReason.signedOut));
      expect((auth.state as AuthBlocked).answers, [BlockedAnswer.logIn]);
      auth.service.blocked.value = ServerBlockedReason.differentServer;
      expect((auth.state as AuthBlocked).answers, [
        BlockedAnswer.resetAndReconnect,
        BlockedAnswer.disconnect,
      ]);
      auth.service.blocked.value = ServerBlockedReason.none;
      expect(auth.state, isA<AuthLive>());
    });

    test('a signed-out device logs in keeping the unsent work, without a '
        'question, and takes no reset', () async {
      final auth = await AuthHarness.launch(
        kind: SessionStartKind.online,
        blocked: ServerBlockedReason.signedOut,
      );
      await auth.commands.reset();
      expect(auth.openQuestion, isNull);
      await auth.commands.logOutKeepingUnsent();
      expect(auth.service.calls, ['logout keep']);
      expect(auth.service.lossReads, 0);
    });

    test('another server can be left through Disconnect', () async {
      final auth = await AuthHarness.launch(
        kind: SessionStartKind.online,
        blocked: ServerBlockedReason.differentServer,
      );
      final done = auth.commands.disconnect();
      auth.confirm(await auth.question());
      await done;
      expect(auth.service.calls, ['resetLocalData', 'reloadSession']);
      expect(auth.service.blockedResets, 0);
    });

    test('does not take the place of another screen, also while a reset '
        'runs', () async {
      final signedOut = await AuthHarness.signedOut();
      signedOut.service.blocked.value = ServerBlockedReason.signedOut;
      expect(signedOut.state, isA<AuthSignIn>());

      final auth = await AuthHarness.live();
      auth.service.resetGate = Completer<void>();
      final done = auth.commands.disconnect();
      auth.confirm(await auth.question());
      await stateWhere(auth.container, (s) => s is AuthResetting);
      auth.service.blocked.value = ServerBlockedReason.differentServer;
      expect(auth.state, isA<AuthResetting>());
      auth.service.resetGate!.complete();
      await done;
    });
  });
}
