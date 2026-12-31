import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/auth/auth.dart';
import 'package:frontend/features/auth/auth_viewmodel.dart';
import 'package:frontend/features/auth/viewmodel/auth_view_model.dart';
import 'package:frontend/models/app/known_server.dart';
import 'package:frontend/models/app/server_answer.dart';
import 'package:frontend/services/allowed_motion.dart';
import 'package:frontend/services/clock.dart';
import 'package:frontend/services/session_service.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/motion.dart';
import 'package:frontend/ui/design/text_field.dart';
import 'package:frontend/ui/design/tokens.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../helpers/fake_session_service.dart';
import '../../../helpers/osml_app.dart';
import '../../../helpers/test_container.dart';

const phone = Size(390, 844);
const desktop = Size(1280, 800);

/// 3 December 2026, 6:04 PM UTC.
const signedInDecember = 1796321040000;

/// 12 October 2026, 8:31 PM UTC.
const signedInOctober = 1791837060000;

const twoServers = [
  KnownServer('music.example.net', signedInAtUtcMs: signedInDecember),
  KnownServer('home.example.org', signedInAtUtcMs: signedInOctober),
];

AllowedMotion motionOf({required bool rain}) => AllowedMotion(
  rain: rain,
  animations: true,
  visualizer: false,
  reduceMotion: ReduceMotion.off,
);

void storedServers(List<KnownServer> servers) =>
    SharedPreferences.setMockInitialValues({
      'knownServers': jsonEncode([
        for (final server in servers)
          {
            'address': server.address,
            'signedInAtUtcMs': server.signedInAtUtcMs,
          },
      ]),
    });

/// The view model held at one state.
class HeldAuthViewModel extends AuthViewModel {
  HeldAuthViewModel(this.held);

  final AuthState held;

  @override
  AuthState build() => held;
}

/// Records the name of each command that is sent.
class RecordingAuthCommands implements AuthCommands {
  final calls = <Symbol>[];

  @override
  dynamic noSuchMethod(Invocation invocation) {
    calls.add(invocation.memberName);
    return Future<void>.value();
  }
}

/// [AuthPages] held at [state], still, or with [rain] behind them.
List<Override> heldAuth(AuthState state, {bool rain = false}) => [
  authStateProvider.overrideWith(() => HeldAuthViewModel(state)),
  authRainProvider.overrideWithValue(rain),
  zoneOffsetProvider.overrideWithValue((_) => Duration.zero),
];

/// The pages of [AuthPages] with the real view model over a scripted session.
class AuthStage {
  AuthStage._(this.tester, this.service, this.container);

  static Future<AuthStage> show(
    WidgetTester tester, {
    SessionStartKind kind = SessionStartKind.serverAddress,
    String? serverUrl,
    String? address,
    String? error,
    List<KnownServer> servers = const [],
    Size window = phone,
    double keyboard = 0,
    double textScale = 1,
    bool rain = false,
    bool motion = false,
    Duration zone = Duration.zero,
    List<Override> overrides = const [],
    Object? startError,
  }) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = window
      ..viewInsets = FakeViewPadding(bottom: keyboard);
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    storedServers(servers);
    final service = FakeSessionService(
      start: SessionStart(kind, serverUrl: serverUrl ?? address, error: error),
    )..startError = startError;
    final container = testContainer(
      overrides: [
        sessionServiceProvider.overrideWithValue(service),
        allowedMotionProvider.overrideWithValue(motionOf(rain: rain)),
        zoneOffsetProvider.overrideWithValue((_) => zone),
        ...overrides,
      ],
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: osmlApp(
          OsmlTokens.dark,
          OsmlMotion(allowed: motion, child: const AuthPages()),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    return AuthStage._(tester, service, container);
  }

  final WidgetTester tester;
  final FakeSessionService service;
  final ProviderContainer container;

  AuthState get state => container.read(authStateProvider);
  AuthCommands get commands => container.read(authCommandsProvider);

  /// Gives the answer of the server at [address] and draws it.
  Future<void> answer(
    String address, {
    bool? signupEnabled = true,
    Duration answerTime = const Duration(milliseconds: 38),
  }) async {
    service
        .answerOf(address)
        .complete(ServerAnswered(answerTime, signupEnabled: signupEnabled));
    await tester.pump();
    await tester.pump();
  }
}

Finder fieldNamed(String label) => find.byWidgetPredicate(
  (widget) => widget is TextField && widget.label == label,
);

Finder buttonCalled(String name) => find.byWidgetPredicate(
  (widget) => widget is Button && (widget.spokenLabel ?? widget.label) == name,
);

TextField fieldOf(WidgetTester tester, String label) =>
    tester.widget<TextField>(fieldNamed(label));

Finder editableOf(String label) =>
    find.descendant(of: fieldNamed(label), matching: find.byType(EditableText));

bool hasFocus(WidgetTester tester, String label) =>
    tester.widget<EditableText>(editableOf(label)).focusNode.hasFocus;

Future<void> type(WidgetTester tester, String label, String text) async {
  await tester.enterText(editableOf(label), text);
  await tester.pump();
}

/// Presses the action key of the keyboard in the field that has the focus.
Future<void> pressAction(WidgetTester tester, TextInputAction action) async {
  await tester.testTextInput.receiveAction(action);
  await tester.pump();
  await tester.pump();
}

Future<void> press(WidgetTester tester, String name) async {
  await tester.ensureVisible(buttonCalled(name));
  await tester.pump();
  await tester.tap(buttonCalled(name));
  await tester.pump();
  await tester.pump();
}
