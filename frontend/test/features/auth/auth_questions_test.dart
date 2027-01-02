import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart' show DatabaseVersionRefused;
import 'package:frontend/features/auth/auth_viewmodel.dart';
import 'package:frontend/services/local_reset_service.dart';
import 'package:frontend/services/logout_losses.dart';
import 'package:frontend/services/session_service.dart';

import '../../helpers/shown_states.dart';
import 'auth_harness.dart';

const _losses = ['2 unsent uploads', LocalResetService.uncountedLossSummary];
const _serversStay = 'The list of servers stays on this device.';

/// One of the questions before a reset: how it is asked, and what its
/// confirm and its Cancel tell the session.
class _Question {
  const _Question(
    this.title,
    this.ask, {
    required this.confirmed,
    this.cancelled = const [],
    this.blockedResets = 0,
  });

  final String title;
  final Future<(AuthHarness, Future<void>)> Function() ask;
  final List<String> confirmed;
  final List<String> cancelled;
  final int blockedResets;
}

final _questions = [
  _Question(
    'Connect to a different server?',
    () async {
      final auth = await AuthHarness.launch();
      auth.service
        ..differentServer = true
        ..losses = _losses;
      return (auth, auth.commands.connect('https://b'));
    },
    confirmed: ['resetForNewServer https://b', 'reloadSession'],
    cancelled: ['cancelPendingSignIn'],
  ),
  _Question(
    'Sign in as bob?',
    () async {
      final auth = await AuthHarness.signedOut();
      auth.service
        ..outcome = const SignInNeedsUserSwitch('bob')
        ..losses = _losses;
      return (auth, auth.commands.signIn('bob', 'secret-pw'));
    },
    confirmed: ['login bob', 'confirmPendingSignIn', 'reloadSession'],
    cancelled: ['login bob', 'cancelPendingSignIn'],
  ),
  _Question(
    'Reset for this server?',
    () async {
      final auth = await AuthHarness.launch(
        kind: SessionStartKind.online,
        blocked: ServerBlockedReason.differentServer,
      );
      auth.service.losses = _losses;
      return (auth, auth.commands.reset());
    },
    confirmed: ['reloadSession'],
    blockedResets: 1,
  ),
  _Question('Reset and disconnect?', () async {
    final auth = await AuthHarness.live();
    auth.service.losses = _losses;
    return (auth, auth.commands.disconnect());
  }, confirmed: ['resetLocalData', 'reloadSession']),
];

void main() {
  setUp(storedPreferences);
  _resetQuestionTests();
  _switchTests();
  _logOutTests();
  _noSessionTests();
  _oneQuestionTests();
}

void _resetQuestionTests() {
  for (final asked in _questions) {
    group(asked.title, () {
      test('lists what would be lost and says the servers stay', () async {
        final (auth, done) = await asked.ask();
        final question = await auth.question();
        expect(question.title, asked.title);
        const lost =
            'These will be lost:\n2 unsent uploads\n'
            'Some unsent changes could not be counted';
        // A question that lists what is deleted says the rest after the list.
        if (question.deletes case final deletes?) {
          expect(deletes.note, endsWith(_serversStay));
          expect(question.body, startsWith(lost));
        } else {
          expect(question.body, contains('$_serversStay\n\n$lost'));
        }
        expect(question.destructive, isTrue);
        auth.cancel(question);
        await done;
      });

      test('Cancel leaves everything as it was', () async {
        final (auth, done) = await asked.ask();
        final question = await auth.question();
        final before = auth.state;
        auth.cancel(question);
        await done;
        expect(auth.service.calls, asked.cancelled);
        expect(auth.service.blockedResets, 0);
        expect(auth.state, before);
      });

      test('the confirm runs once', () async {
        final (auth, done) = await asked.ask();
        final question = await auth.question();
        auth.confirm(question);
        auth.confirm(question);
        await done;
        expect(auth.service.calls, asked.confirmed);
        expect(auth.service.blockedResets, asked.blockedResets);
      });
    });
  }
}

void _switchTests() {
  group('a different server', () {
    test('found at sign-in asks and resets for that address', () async {
      final auth = await AuthHarness.signedOut();
      auth.service.outcome = const SignInDifferentServer('https://s');
      final done = auth.commands.signIn('sam', 'secret-pw');
      final question = await auth.question();
      expect(question.title, 'Connect to a different server?');
      expect(question.body, startsWith('The server at https://s is not'));
      expect(auth.state, isSignIn(username: 'sam'));
      auth.confirm(question);
      await done;
      expect(auth.service.switchedTo, ['https://s']);
    });

    test('with nothing to lose lists nothing', () async {
      final auth = await AuthHarness.launch();
      auth.service.differentServer = true;
      final done = auth.commands.connect('https://b');
      final question = await auth.question();
      expect(question.body, endsWith(_serversStay));
      auth.cancel(question);
      await done;
    });
  });
}

void _logOutTests() {
  group('Log out', () {
    test('with nothing unsent asks nothing', () async {
      final auth = await AuthHarness.live();
      await auth.commands.logOut();
      expect(auth.openQuestion, isNull);
      expect(auth.service.calls, ['logout']);
      expect(auth.state, isA<AuthSignIn>());
    });

    test('with counts that could not be read asks first; Cancel keeps the '
        'session, the confirm logs out once', () async {
      final auth = await AuthHarness.live();
      auth.service.logoutLosses = LogoutLosses.unknown;
      final first = auth.commands.logOut();
      var question = await auth.question();
      expect(question.title, 'Sign out and discard unsent changes?');
      expect(
        question.body,
        contains('Some unsent changes could not be counted.'),
      );
      expect(question.body, isNot(contains(_serversStay)));
      expect(question.body, contains('If you sign out, this device stops'));
      expect(question.confirmLabel, 'Sign out and discard');
      auth.cancel(question);
      await first;
      expect(auth.service.calls, isEmpty);
      expect(auth.state, isA<AuthLive>());
      final second = auth.commands.logOut();
      question = await auth.question();
      auth.confirm(question);
      await second;
      expect(auth.service.calls, ['logout']);
    });

    test('lists the counts that were read', () async {
      final auth = await AuthHarness.live();
      auth.service.logoutLosses = const LogoutLosses(
        unsentUploads: 2,
        reviewDrafts: 0,
        unsentReviews: 0,
        unsentCancels: 0,
        unsentDeletions: 0,
        unconfirmedDeletions: 1,
      );
      final done = auth.commands.logOut();
      final question = await auth.question();
      expect(
        question.body,
        contains(
          "2 uploads that didn't finish\n"
          "1 track deletion the server hasn't confirmed",
        ),
      );
      auth.cancel(question);
      await done;
    });

    test('a failed one still ends at signing in', () async {
      final auth = await AuthHarness.live();
      auth.service.logoutError = StateError('could not clear');
      await auth.commands.logOut();
      expect(auth.state, isA<AuthSignIn>());
    });
  });
}

void _noSessionTests() {
  test('without an open app, Log out and Disconnect do nothing', () async {
    final closed = [
      await AuthHarness.launch(),
      await AuthHarness.signedOut(),
      await AuthHarness.launch(kind: SessionStartKind.credentialsUnavailable),
      await AuthHarness.launch(startError: StateError('x')),
      await AuthHarness.launch(startError: DatabaseVersionRefused(2, 3)),
    ];
    for (final auth in closed) {
      final before = auth.state;
      await auth.commands.logOut();
      await auth.commands.logOutKeepingUnsent();
      await auth.commands.disconnect();
      expect(auth.state, before);
      expect(auth.service.calls, isEmpty);
      expect(auth.service.lossReads, 0);
    }
  });
}

void _oneQuestionTests() {
  group('one question at a time', () {
    test('presses while the losses are read or the question is open send '
        'nothing', () async {
      final auth = await AuthHarness.live();
      auth.service.lossesGate = Completer<void>();
      final first = auth.commands.disconnect();
      await auth.commands.disconnect();
      await auth.commands.logOut();
      await auth.commands.logOutKeepingUnsent();
      expect(auth.service.lossReads, 1);
      auth.service.lossesGate!.complete();
      final question = await auth.question();
      await auth.commands.disconnect();
      expect(auth.openQuestion, same(question));
      auth.cancel(question);
      await first;
      expect(auth.service.calls, isEmpty);
      final again = auth.commands.disconnect();
      auth.cancel(await auth.question());
      await again;
      expect(auth.service.lossReads, 2);
    });

    test('presses while a log-out runs send nothing', () async {
      final auth = await AuthHarness.live();
      auth.service.logoutGate = Completer<void>();
      final first = auth.commands.logOutKeepingUnsent();
      await auth.commands.logOut();
      await auth.commands.logOutKeepingUnsent();
      await auth.commands.disconnect();
      auth.service.logoutGate!.complete();
      await first;
      expect(auth.service.calls, ['logout keep']);
    });

    test('presses while a reset runs send nothing', () async {
      final auth = await AuthHarness.live();
      auth.service.resetGate = Completer<void>();
      final first = auth.commands.disconnect();
      auth.confirm(await auth.question());
      await auth.container.shows(authStateProvider, (s) => s is AuthResetting);
      await auth.commands.disconnect();
      await auth.commands.logOut();
      await auth.commands.logOutKeepingUnsent();
      auth.service.resetGate!.complete();
      await first;
      expect(auth.service.lossReads, 1);
      expect(auth.service.calls, ['resetLocalData', 'reloadSession']);
    });
  });
}
