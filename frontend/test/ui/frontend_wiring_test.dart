import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/api_client_provider.dart';
import 'package:frontend/features/auth/auth.dart';
import 'package:frontend/features/auth/auth_viewmodel.dart';
import 'package:frontend/main.dart';
import 'package:frontend/playback/audio_dependencies.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/playback/audio_service_bridge.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/allowed_motion.dart';
import 'package:frontend/services/capabilities.dart';
import 'package:frontend/services/credential_store.dart';
import 'package:frontend/services/recovery/recoverable.dart';
import 'package:frontend/services/recovery/recovery_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/devices.dart';
import '../helpers/fake_secure_backend.dart';
import '../helpers/no_recovery.dart';
import '../helpers/pump_app.dart' show teardownTree;
import '../helpers/recording_queue_player.dart';
import '../helpers/test_database.dart';

Future<void> _pumpFrontend(
  WidgetTester tester, {
  AudioServiceBridge? bridge,
  RecordingQueuePlayer? player,
  http.Client? server,
}) async {
  SharedPreferences.setMockInitialValues({}); // login screen, no session
  final db = testDatabase();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        apiClientProvider.overrideWithValue(
          testApiClient(
            'http://localhost:8000',
            server ??
                MockClient((_) async => fail('login screen makes no requests')),
          ),
        ),
        databaseProvider.overrideWithValue(db),
        audioServiceProvider.overrideWithValue(bridge ?? AudioServiceBridge()),
        queuePlayerProvider.overrideWith(
          () => player ?? RecordingQueuePlayer(),
        ),
        recoveryServiceProvider.overrideWith(NoRecovery.new),
        capabilitiesProvider.overrideWithValue(iPhoneDevice),
      ],
      child: const Frontend(),
    ),
  );
  await tester.pump();
}

void main() {
  _mediaInputTest();
  _reduceMotionTest();
  _recoveryTest();
  _restartTest();
}

/// The app root keeps playbackWiringProvider alive for the whole provider
/// scope, from before the sign-in gate has connected.
void _mediaInputTest() {
  testWidgets('the app root binds OS media input for the scope lifetime', (
    tester,
  ) async {
    final bridge = AudioServiceBridge();
    final player = RecordingQueuePlayer();
    await _pumpFrontend(tester, bridge: bridge, player: player);
    await bridge.play();
    expect(player.calls, ['resume']);

    // Scope gone (e.g. a reset rebuilt it): the binding goes with it.
    await tester.pumpWidget(const SizedBox.shrink());
    await bridge.play();
    expect(player.calls, ['resume'], reason: 'unbound with its scope');
  });
}

void _reduceMotionTest() {
  testWidgets("the app root passes on a change of the system's reduce motion", (
    tester,
  ) async {
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await _pumpFrontend(tester);
    final scope = ProviderScope.containerOf(
      tester.element(find.byType(Frontend)),
    );
    expect(scope.read(allowedMotionProvider).animations, isTrue);

    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(reduceMotion: true);
    expect(scope.read(allowedMotionProvider).animations, isFalse);

    await tester.pumpWidget(const SizedBox.shrink());
  });
}

void _recoveryTest() {
  testWidgets('recovery is asked for at the start and when the connection '
      'comes back, and a failed request puts the app offline', (tester) async {
    await _pumpFrontend(
      tester,
      server: MockClient((_) async => throw http.ClientException('no route')),
    );
    final scope = ProviderScope.containerOf(
      tester.element(find.byType(Frontend)),
    );
    final recovery = scope.read(recoveryServiceProvider) as NoRecovery;
    expect(recovery.asked, [RecoveryTrigger.coldStart]);

    await expectLater(
      scope.read(apiClientProvider).getJson(['tracks'], retry: false),
      throwsA(isA<NetworkException>()),
    );
    expect(scope.read(offlineModeProvider), isTrue);
    expect(scope.read(offlineModeProvider.notifier).isPolling, isTrue);
    await tester.pump();
    expect(recovery.asked, [RecoveryTrigger.coldStart]);

    scope.read(offlineModeProvider.notifier).exitOffline();
    await tester.pump();
    expect(recovery.asked, [
      RecoveryTrigger.coldStart,
      RecoveryTrigger.networkRecovered,
    ]);

    await tester.pumpWidget(const SizedBox.shrink());
  });
}

void _restartTest() {
  testWidgets('a restarted app reads the saved address and the stored '
      'sign-in', (tester) async {
    SharedPreferences.setMockInitialValues({'serverUrl': 'http://saved:1'});
    final keychain = FakeSecureBackend();
    const signedIn = Credentials(
      token: 'api-token',
      mediaToken: 'media-token',
      userId: 7,
      username: 'alice',
    );
    await TestCredentialStore(secure: keychain).save(signedIn);

    await tester.pumpWidget(
      FrontendApp(
        db: testDatabase(),
        audioHandler: AudioServiceBridge(),
        coverArtDirectory: Directory('unused'),
        credentialStore: TestCredentialStore(secure: keychain),
        capabilities: iPhoneDevice,
        testOverrides: [
          authStateProvider.overrideWithBuild((_, _) => const AuthStarting()),
          recoveryServiceProvider.overrideWith(NoRecovery.new),
        ],
      ),
    );
    await tester.pump();
    await tester.pump();

    final scope = ProviderScope.containerOf(
      tester.element(find.byType(AuthGate)),
    );
    expect(scope.read(sessionUrlProvider), 'http://saved:1');
    expect(scope.read(credentialsProvider), signedIn);

    await teardownTree(tester);
  });
}
