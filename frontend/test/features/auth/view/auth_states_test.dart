import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart' show DatabaseVersionRefused;
import 'package:frontend/features/auth/auth.dart';
import 'package:frontend/features/auth/auth_viewmodel.dart';
import 'package:frontend/features/auth/view/auth_card.dart';
import 'package:frontend/features/auth/view/wandering_patches.dart';
import 'package:frontend/models/app/confirm_prompt.dart';
import 'package:frontend/models/server_blocked_reason.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/display.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../../helpers/osml_app.dart';
import '../../../helpers/test_container.dart';
import 'auth_stage.dart';

void main() {
  _stateTableTest();
  _databaseTests();
}

/// A state, the title it shows, and what each of its buttons sends, in the
/// order of the buttons.
typedef _Row = ({
  AuthState state,
  String? title,
  Map<String, Symbol> buttons,
  bool isOnCard,
});

_Row _row(
  AuthState state,
  String? title, [
  Map<String, Symbol> buttons = const {},
  bool isOnCard = true,
]) => (state: state, title: title, buttons: buttons, isOnCard: isOnCard);

const _savedSessionButtons = {
  'Sign in again': #logInAgain,
  'Try again': #tryAgain,
};
const _resetButton = {'Reset and disconnect': #reset};

final _rows = <_Row>[
  _row(const AuthStarting(), 'Starting'),
  _row(
    const AuthCredentialsUnreadable(),
    'Sign-in not read',
    _savedSessionButtons,
  ),
  _row(const AuthLaunchFailed(), 'Launch failed', _savedSessionButtons),
  _row(const AuthDatabaseOlder(), 'Reset and disconnect?', _resetButton),
  _row(const AuthDatabaseNewer(), 'Update needed', _resetButton),
  _row(const AuthResetting(), 'Resetting'),
  _row(const AuthSigningOut(), 'Signing out'),
  _row(
    const AuthResetIncomplete(title: 'Sign-in not saved', message: 'Why.'),
    'Sign-in not saved',
    {'OK': #acknowledgeReset},
  ),
  _row(const AuthBlocked(ServerBlockedReason.signedOut), 'Signed out', {
    'Sign in': #logOutKeepingUnsent,
  }),
  _row(
    const AuthBlocked(ServerBlockedReason.differentServer),
    'Different server',
    {'Reset and disconnect': #disconnect, 'Reset and reconnect': #reset},
  ),
  _row(const AuthLive(), null, const {}, false),
  _row(AuthConnect(knownServers: const []), 'Connect', {'Connect': #connect}),
  _row(const AuthSignIn(serverUrl: 'https://s'), 'Sign in', {
    'Sign in': #signIn,
    'Create account': #pressCreateAccount,
    'Change server': #changeServer,
  }),
  _row(const AuthSignIn(isCreatingAccount: true), 'New account', {
    'Create account': #register,
    'I have an account': #pressHaveAccount,
  }),
];

/// The states whose page says what a reset deletes.
const _listingStates = <AuthState>[
  AuthDatabaseOlder(),
  AuthDatabaseNewer(),
  AuthBlocked(ServerBlockedReason.differentServer),
];

void _stateTableTest() {
  testWidgets('each state has its page, on the card over the patches, and '
      'each of its buttons sends one command', (tester) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    for (final row in _rows) {
      final reason = '${row.state.runtimeType} ${row.state.fields}';
      final commands = RecordingAuthCommands();
      await tester.pumpWidget(
        UncontrolledProviderScope(
          key: UniqueKey(),
          container: testContainer(
            overrides: [
              ...heldAuth(row.state),
              authCommandsProvider.overrideWithValue(commands),
            ],
          ),
          child: osmlApp(OsmlTokens.dark, const AuthPages()),
        ),
      );
      final title = row.title;
      expect(
        find.byWidgetPredicate((w) => w is Display && w.text == title),
        title == null ? findsNothing : findsOneWidget,
        reason: reason,
      );
      expect(
        _said('downloaded tracks'),
        _listingStates.contains(row.state) ? findsOneWidget : findsNothing,
        reason: reason,
      );
      final shown = tester.widgetList<Button>(find.byType(Button));
      expect(
        shown.map((button) => button.label),
        row.buttons.keys,
        reason: reason,
      );
      for (final MapEntry(key: label, value: command) in row.buttons.entries) {
        commands.calls.clear();
        await press(tester, label);
        expect(commands.calls, [command], reason: '$reason $label');
      }
      final hasPatches = switch (row.state) {
        AuthConnect() || AuthSignIn(isCreatingAccount: true) => false,
        _ => row.isOnCard,
      };
      expect(
        find.byType(WanderingPatches),
        hasPatches ? findsOneWidget : findsNothing,
        reason: reason,
      );
      if (row.state is! AuthConnect && row.state is! AuthSignIn) {
        final drawn = row.isOnCard ? findsOneWidget : findsNothing;
        expect(find.byType(AuthCard), drawn, reason: reason);
        if (row.isOnCard) {
          // As high as drawn with the list, else as what it says.
          expect(
            tester.getSize(find.byType(AuthCard)).height,
            _listingStates.contains(row.state)
                ? greaterThanOrEqualTo(520)
                : lessThan(520),
            reason: reason,
          );
        }
      }
    }
  });
}

Finder _said(String part) => find.textContaining(part);

void _databaseTests() {
  testWidgets('on data from a newer build the advice stands above Reset, which '
      'asks before it removes anything, in a window too low for the page', (
    tester,
  ) async {
    final stage = await AuthStage.show(
      tester,
      startError: DatabaseVersionRefused(8, 3),
      window: const Size(390, 420),
    );
    final reset = buttonCalled('Reset and disconnect');
    expect(_said('downloaded tracks'), findsOneWidget);
    expect(
      tester.getBottomLeft(_said('TestFlight')).dy,
      lessThan(tester.getTopLeft(reset).dy),
    );
    expect(tester.getTopLeft(reset).dy, greaterThan(420));

    await press(tester, 'Reset and disconnect');

    final question = stage.container.read(activePromptProvider);
    expect(question?.title, 'Reset and disconnect?');
    expect(stage.service.calls, isEmpty);
  });

  testWidgets('data from an older build is reset without advice to install', (
    tester,
  ) async {
    await AuthStage.show(tester, startError: DatabaseVersionRefused(2, 3));
    expect(_said('older version of the app'), findsOneWidget);
    expect(_said('downloaded tracks'), findsOneWidget);
    expect(_said('TestFlight'), findsNothing);
  });
}
