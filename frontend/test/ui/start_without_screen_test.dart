// Android starts the app for a headset or a car without its screen.
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/main.dart';
import 'package:frontend/playback/audio_service_bridge.dart';
import 'package:frontend/services/app_lifecycle_service.dart';
import 'package:frontend/services/capabilities.dart';
import 'package:frontend/services/history/history_providers.dart';
import 'package:frontend/services/history/history_sync_triggers.dart';
import 'package:frontend/services/recovery/recovery_service.dart';
import 'package:frontend/services/session_service.dart';
import 'package:frontend/ui/home/home_suggestions_controller.dart';
import 'package:frontend/ui/player_controller.dart';
import 'package:frontend/ui/session_controller.dart';
import 'package:frontend/ui/shell/home_visibility.dart';
import 'package:frontend/ui/startup_gate.dart';

import '../helpers/devices.dart';
import '../helpers/fake_secure_backend.dart';
import '../helpers/no_recovery.dart';
import '../helpers/pump_app.dart' show teardownTree;
import '../helpers/test_database.dart';
import '../helpers/upload_manager_harness.dart' show ManualTimers;
import 'fake_home_suggestions_controls.dart';
import 'fake_player_controls.dart';
import 'fake_session_controls.dart';

void main() {
  _historyTests();
  _homeTests();
}

/// The app on Android. [timers] are those of its history requests, which are
/// kept in [requests].
Widget _app(List<String> requests, ManualTimers timers) {
  final directory = Directory('unused');
  return FrontendApp(
    db: testDatabase(),
    audioHandler: AudioServiceBridge(),
    coverArtDirectory: directory,
    loadSessionUrl: () async => null,
    credentialStore: FakeKeychainStore(FakeSecureBackend(), directory),
    loadCredentials: () async => null,
    capabilities: androidDevice,
    testOverrides: [
      sessionControlsProvider.overrideWith(
        (_) => FakeSessionControls(phase: SessionPhase.starting),
      ),
      recoveryServiceProvider.overrideWith(NoRecovery.new),
      playerControlsProvider.overrideWithValue(FakePlayerControls()),
      historySyncTriggersProvider.overrideWith((ref) {
        final triggers = HistorySyncTriggers(
          request: requests.add,
          timer: timers.call,
        )..setOnline(true);
        ref.onDispose(triggers.dispose);
        return triggers;
      }),
    ],
  );
}

void _historyTests() {
  testWidgets('history is not requested until the screen is opened, and a '
      'later sign-in on that screen goes on requesting it', (tester) async {
    final requests = <String>[];
    final timers = ManualTimers();
    ProviderContainer scope() =>
        ProviderScope.containerOf(tester.element(find.byType(StartupGate)));
    tester.binding.resetInternalState();
    await tester.pumpWidget(_app(requests, timers));
    await tester.pump();
    final first = scope();
    expect(first.read(appIsInFrontProvider), isFalse);
    timers.fire(const Duration(seconds: 30));
    expect(requests, isEmpty);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    expect(first.read(appIsInFrontProvider), isTrue);
    timers.fire(const Duration(seconds: 30));
    expect(requests, ['poll']);

    await first.read(onSessionChangedProvider)!();
    await tester.pump();
    expect(scope(), isNot(same(first)));
    expect(scope().read(appIsInFrontProvider), isTrue);
    timers.fire(const Duration(seconds: 30));
    expect(requests, ['poll', 'poll']);
    await teardownTree(tester);
  });
}

void _homeTests() {
  testWidgets('Home is not taken for visible until the screen is '
      'opened', (tester) async {
    final suggestions = FakeHomeSuggestionsControls();
    addTearDown(suggestions.dispose);
    tester.binding.resetInternalState();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          capabilitiesProvider.overrideWithValue(androidDevice),
          homeSuggestionsControlsProvider.overrideWithValue(suggestions),
        ],
        child: const HomeVisibility(child: SizedBox()),
      ),
    );
    expect(suggestions.visible, [false]);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    expect(suggestions.visible, [false, true]);
  });
}
