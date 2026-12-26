import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:frontend/ui/settings_controller.dart';
import 'package:frontend/ui/settings_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/pump_app.dart';
import '../../helpers/test_credentials.dart';
import '../../helpers/test_offline.dart';

class _FailingSettings implements SettingsControls {
  @override
  Future<void> set<T extends Object>(Setting<T> setting, T value) async =>
      throw StateError('prefs write failed');
  @override
  void onSettingsOpened() {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets('a download quality that is not saved says so and stays as '
      'stored', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await pumpApp(
      tester,
      const SettingsPage(),
      surface: const Size(800, 3000),
      overrides: [
        sharedPreferencesProvider.overrideWith((_) async => prefs),
        credentialStoreTestOverride(),
        offlineModeProvider.overrideWith(() => TestOffline(false)),
        settingsControlsProvider.overrideWithValue(_FailingSettings()),
      ],
    );
    await tester.pumpAndSettle();
    final download = find.byType(DropdownButton<String>).last;

    await tester.tap(download);
    await tester.pumpAndSettle();
    await tester.tap(find.text('128 kbps').last);
    await tester.pumpAndSettle();

    expect(find.text("Couldn't save this setting."), findsOneWidget);
    expect(tester.widget<DropdownButton<String>>(download).value, 'original');
  });
}
