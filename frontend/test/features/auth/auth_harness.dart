import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/features/auth/auth_viewmodel.dart';
import 'package:frontend/models/app/confirm_prompt.dart';
import 'package:frontend/models/app/server_answer.dart';
import 'package:frontend/models/downloads_usage.dart';
import 'package:frontend/services/capabilities.dart';
import 'package:frontend/services/credential_store.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/session_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/devices.dart';
import '../../helpers/fake_secure_backend.dart';
import '../../helpers/fake_session_service.dart';
import '../../helpers/server_binding.dart';
import '../../helpers/session_parts.dart';
import '../../helpers/test_container.dart';
import '../../helpers/test_database.dart';

/// The auth view model over a scripted session.
class AuthHarness {
  AuthHarness._(this.service, this.container);

  /// Launches into [start], or into the fault [startError], and waits until
  /// the launch has led somewhere.
  static Future<AuthHarness> launch({
    SessionStartKind kind = SessionStartKind.serverAddress,
    String? serverUrl,
    String? error,
    Object? startError,
    ServerBlockedReason blocked = ServerBlockedReason.none,
    List<Override> overrides = const [],
    DownloadsUsage? downloads,
  }) async {
    final service = FakeSessionService(
      start: SessionStart(kind, serverUrl: serverUrl, error: error),
    )..startError = startError;
    service.blocked.value = blocked;
    final container = testContainer(
      overrides: [
        sessionServiceProvider.overrideWithValue(service),
        downloadedStatsProvider.overrideWith(
          (_) => Stream.fromIterable([?downloads]),
        ),
        ...overrides,
      ],
    );
    await launched(container);
    // The app keeps the count in sight, as the Settings page does.
    container.listen(downloadedStatsProvider, (_, _) {});
    await pumpEventQueue();
    return AuthHarness._(service, container);
  }

  static Future<AuthHarness> signedOut() =>
      launch(kind: SessionStartKind.logIn, serverUrl: 'https://s');

  static Future<AuthHarness> live() => launch(kind: SessionStartKind.online);

  final FakeSessionService service;
  final ProviderContainer container;

  AuthState get state => container.read(authStateProvider);
  AuthCommands get commands => container.read(authCommandsProvider);

  /// Gives [address]'s [answer] to whoever asked it.
  Future<void> answer(String address, ServerAnswer? answer) {
    final completer = service.answerOf(address)..complete(answer);
    return completer.future;
  }

  /// The open question, waiting for one when none is open.
  Future<ConfirmPrompt> question() => nextQuestion(container);

  ConfirmPrompt? get openQuestion => container.read(activePromptProvider);

  void confirm(ConfirmPrompt question) =>
      container.read(promptCommandsProvider).confirm(question);

  void cancel(ConfirmPrompt question) =>
      container.read(promptCommandsProvider).cancel(question);
}

/// Sets this device's stored preferences.
void storedPreferences([Map<String, Object> values = const {}]) =>
    SharedPreferences.setMockInitialValues(values);

/// The first state, now or later, that [wanted] accepts.
Future<AuthState> stateWhere(
  ProviderContainer container,
  bool Function(AuthState state) wanted,
) {
  final found = Completer<AuthState>();
  container.listen(authStateProvider, (_, state) {
    if (!found.isCompleted && wanted(state)) found.complete(state);
  }, fireImmediately: true);
  return found.future;
}

Future<AuthState> launched(ProviderContainer container) => stateWhere(
  container,
  (state) => state is! AuthStarting && state is! AuthResetting,
);

Future<ConfirmPrompt> nextQuestion(ProviderContainer container) {
  final found = Completer<ConfirmPrompt>();
  container.listen(activePromptProvider, (_, question) {
    if (!found.isCompleted && question != null) found.complete(question);
  }, fireImmediately: true);
  return found.future;
}

Matcher isSignIn({Object? error, Object? username = ''}) => isA<AuthSignIn>()
    .having((s) => s.error, 'error', error)
    .having((s) => s.username, 'username', username);

/// A launched view model over the real session on an iPhone, which requires
/// https. Its server gives [answer] to each request; the requests are listed.
Future<(ProviderContainer, List<http.Request>)> realSession([
  http.Response Function(http.Request request)? answer,
]) async {
  final db = testDatabase();
  final gate = ControlledGate(db);
  addTearDown(gate.dispose);
  final directory = await Directory.systemTemp.createTemp('osml-auth-');
  addTearDown(() => directory.delete(recursive: true));
  final requests = <http.Request>[];
  final transport = MockClient((request) async {
    requests.add(request);
    return answer?.call(request) ?? http.Response('{}', 500);
  });
  final container = testContainer(
    db: db,
    gate: gate.gate,
    overrides: [
      ...sessionApiOverrides(
        authenticated: testApiClient('https://s', transport),
        unauthenticated: (url) => testApiClient(url, transport),
      ),
      ...sessionOverrides(
        store: CredentialStore(
          secure: FakeSecureBackend(),
          directory: directory,
          capabilities: iPhoneDevice,
        ),
      ),
      capabilitiesProvider.overrideWithValue(iPhoneDevice),
    ],
  );
  await launched(container);
  return (container, requests);
}
