import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/api_client_provider.dart';
import 'package:frontend/main.dart';
import 'package:frontend/playback/audio_dependencies.dart';
import 'package:frontend/playback/audio_service_bridge.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/allowed_motion.dart';
import 'package:frontend/services/capabilities.dart';
import 'package:frontend/services/recovery/recoverable.dart';
import 'package:frontend/services/recovery/recovery_service.dart';
import 'package:frontend/ui/player_controller.dart';
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/devices.dart';
import '../helpers/test_database.dart';
import 'fake_player_controls.dart';

class _NoRecovery extends RecoveryService {
  _NoRecovery(super.ref);
  @override
  Future<void> runFor(RecoveryTrigger trigger) async {}
}

Future<void> _pumpFrontend(
  WidgetTester tester, {
  AudioServiceBridge? bridge,
  FakePlayerControls? controls,
}) async {
  SharedPreferences.setMockInitialValues({}); // login screen, no session
  final db = testDatabase();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        apiClientProvider.overrideWithValue(
          testApiClient(
            'http://localhost:8000',
            MockClient((_) async => fail('login screen makes no requests')),
          ),
        ),
        databaseProvider.overrideWithValue(db),
        audioServiceProvider.overrideWithValue(bridge ?? AudioServiceBridge()),
        playerControlsProvider.overrideWithValue(
          controls ?? FakePlayerControls(),
        ),
        recoveryServiceProvider.overrideWith(_NoRecovery.new),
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
}

/// The app root keeps playbackWiringProvider alive for the whole provider
/// scope, from before StartupGate has connected.
void _mediaInputTest() {
  testWidgets('the app root binds OS media input for the scope lifetime', (
    tester,
  ) async {
    final bridge = AudioServiceBridge();
    final controls = FakePlayerControls();
    await _pumpFrontend(tester, bridge: bridge, controls: controls);
    await bridge.play();
    expect(controls.calls, ['play']);

    // Scope gone (e.g. a reset rebuilt it): the binding goes with it.
    await tester.pumpWidget(const SizedBox.shrink());
    expect(bridge.onPlay, isNull);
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
