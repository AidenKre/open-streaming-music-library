// Settings registers a "Home" section with one toggle per hideable Home
// rail. A toggle shows whether the rail is shown; flipping it goes through
// the Settings controller and is stored on this device.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/api_client_provider.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:frontend/ui/settings_controller.dart';
import 'package:frontend/ui/settings_page.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/pump_app.dart';
import '../../helpers/test_credentials.dart';
import '../../helpers/test_offline.dart';

/// Records the Home toggles; everything else is irrelevant here.
class _RecordingSettings implements SettingsControls {
  final calls = <(Setting<Object>, Object)>[];

  @override
  bool get canChangeServerQuality => true;
  @override
  Future<void> setStreamQualityDefault(String quality) async {}
  @override
  void setStreamQualityForSession(String quality) {}
  @override
  Future<void> set<T extends Object>(Setting<T> setting, T value) async =>
      calls.add((setting, value));
  @override
  void onSettingsOpened() {}
}

/// Every Home toggle fails to save (a SharedPreferences failure).
class _FailingSettings extends _RecordingSettings {
  @override
  Future<void> set<T extends Object>(Setting<T> setting, T value) async =>
      throw StateError('prefs write failed');
}

const _showRediscover = 'Show Rediscover';
const _showMore = 'Show More from your artists';

void main() {
  final api = testApiClient(
    'http://localhost:8000',
    MockClient((_) async => http.Response('{}', 200)),
  );

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    final originalSyncTimeout = SettingsNotifier.backendSyncTimeout;
    addTearDown(
      () => SettingsNotifier.backendSyncTimeout = originalSyncTimeout,
    );
    SettingsNotifier.backendSyncTimeout = const Duration(milliseconds: 200);
  });

  Future<void> pumpSettings(
    WidgetTester tester, {
    List<Override> overrides = const [],
  }) async {
    final prefs = await SharedPreferences.getInstance();
    await pumpApp(
      tester,
      const SettingsPage(),
      surface: const Size(800, 3000),
      overrides: [
        apiClientProvider.overrideWithValue(api),
        sharedPreferencesProvider.overrideWith((_) async => prefs),
        credentialStoreTestOverride(),
        offlineModeProvider.overrideWith(() => TestOffline(false)),
        ...overrides,
      ],
      wrap: (home, overrides) => ProviderScope(
        overrides: overrides,
        child: MaterialApp(
          theme: ThemeData(splashFactory: NoSplash.splashFactory),
          home: home,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  bool switchValue(WidgetTester tester, String title) => tester
      .widget<SwitchListTile>(find.widgetWithText(SwitchListTile, title))
      .value;

  testWidgets('a Home section after Notifications holds both toggles, on by '
      'default', (tester) async {
    await pumpSettings(tester);
    expect(find.byKey(const ValueKey('settings.section.home')), findsOneWidget);
    final notifications = tester
        .getTopLeft(
          find.byKey(const ValueKey('settings.section.notifications')),
        )
        .dy;
    final home = tester
        .getTopLeft(find.byKey(const ValueKey('settings.section.home')))
        .dy;
    final tools = tester
        .getTopLeft(
          find.byKey(const ValueKey('settings.section.library_tools')),
        )
        .dy;
    expect(notifications < home && home < tools, isTrue);
    expect(switchValue(tester, _showRediscover), isTrue);
    expect(switchValue(tester, _showMore), isTrue);
    await teardownTree(tester);
  });

  testWidgets('a stored hidden rail shows its toggle off', (tester) async {
    SharedPreferences.setMockInitialValues({
      'settings.home.showMoreFromArtists': false,
    });
    await pumpSettings(tester);
    expect(switchValue(tester, _showRediscover), isTrue);
    expect(switchValue(tester, _showMore), isFalse);
    await teardownTree(tester);
  });

  testWidgets('a toggle sends its setting to the Settings controller', (
    tester,
  ) async {
    final settings = _RecordingSettings();
    await pumpSettings(
      tester,
      overrides: [settingsControlsProvider.overrideWithValue(settings)],
    );
    await tester.tap(find.widgetWithText(SwitchListTile, _showRediscover));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(SwitchListTile, _showMore));
    await tester.pumpAndSettle();
    expect(settings.calls, [
      (Setting.showRediscover, false),
      (Setting.showMoreFromArtists, false),
    ]);
    await teardownTree(tester);
  });

  // A failed save is not an uncaught async error; the user is told
  // and the switch keeps showing the stored state.
  testWidgets('a toggle whose save fails says so and stays as stored', (
    tester,
  ) async {
    await pumpSettings(
      tester,
      overrides: [
        settingsControlsProvider.overrideWithValue(_FailingSettings()),
      ],
    );
    await tester.tap(find.widgetWithText(SwitchListTile, _showRediscover));
    await tester.pumpAndSettle();
    expect(find.text("Couldn't save this setting."), findsOneWidget);
    expect(switchValue(tester, _showRediscover), isTrue);
    await teardownTree(tester);
  });

  testWidgets('switching a rail off and on again persists through the real '
      'controller', (tester) async {
    await pumpSettings(tester);
    await tester.tap(find.widgetWithText(SwitchListTile, _showRediscover));
    await tester.pumpAndSettle();
    expect(switchValue(tester, _showRediscover), isFalse);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('settings.home.showRediscover'), isFalse);

    await tester.tap(find.widgetWithText(SwitchListTile, _showRediscover));
    await tester.pumpAndSettle();
    expect(switchValue(tester, _showRediscover), isTrue);
    expect(prefs.getBool('settings.home.showRediscover'), isTrue);
    await teardownTree(tester);
  });
}
