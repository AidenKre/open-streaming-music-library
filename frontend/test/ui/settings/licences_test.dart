// The licences of the typefaces can be read in the app.
import 'package:flutter/foundation.dart' show LicenseRegistry;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/settings/settings_viewmodel.dart'
    show LinkRow, SettingsSection, contributedSettingsRowsProvider;
import 'package:frontend/main.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/activity/activity_registration.dart';
import 'package:frontend/ui/session_controller.dart';
import 'package:frontend/ui/settings_page.dart';
import 'package:frontend/ui/shell/settings_rows.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/pump_app.dart';
import '../../helpers/signed_in_app.dart';
import '../../helpers/test_container.dart';
import '../../helpers/test_credentials.dart';
import '../../helpers/test_offline.dart';
import '../fake_session_controls.dart';

void main() {
  _oldPageTests();
  _newPageTests();
}

void _oldPageTests() {
  testWidgets('Licences in Settings leads to the licence text of each '
      'typeface', (tester) async {
    addTearDown(LicenseRegistry.reset);
    // A text that an earlier test began to read belongs to the clock of that
    // test and would never arrive here.
    rootBundle.clear();
    addFontLicences();
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await pumpApp(
      tester,
      signedInApp(root: const SettingsPage()),
      surface: const Size(800, 3000),
      overrides: [
        sharedPreferencesProvider.overrideWith((_) async => prefs),
        credentialStoreTestOverride(),
        offlineModeProvider.overrideWith(() => TestOffline(false)),
        sessionControlsProvider.overrideWithValue(FakeSessionControls()),
      ],
      wrap: (home, overrides) => ProviderScope(
        overrides: overrides,
        child: MaterialApp(home: home),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Licences'));
    await tester.pumpAndSettle();

    for (final (typeface, owner) in const [
      (
        'Atkinson Hyperlegible Mono',
        'The Atkinson Hyperlegible Mono Project Authors',
      ),
      ('IBM Plex Mono', 'IBM Corp.'),
    ]) {
      await tester.tap(find.text(typeface));
      await tester.pumpAndSettle();
      expect(find.textContaining(owner), findsWidgets, reason: typeface);
      expect(
        find.textContaining('SIL OPEN FONT LICENSE'),
        findsWidgets,
        reason: typeface,
      );
      await tester.pageBack();
      await tester.pumpAndSettle();
    }
    await teardownTree(tester);
  });
}

void _newPageTests() {
  test('the new Settings page has the link to the licences under About', () {
    final container = testContainer(
      overrides: [
        settingsRowsOverride,
        // The row of the notifications counts the feed, which has no sources.
        activitySourcesProvider.overrideWithValue(const []),
      ],
    );

    expect(
      container.read(contributedSettingsRowsProvider)[SettingsSection.about],
      [
        isA<LinkRow>().having(
          (row) => row.destination,
          'destination',
          isA<OpenLicences>(),
        ),
      ],
    );
  });
}
