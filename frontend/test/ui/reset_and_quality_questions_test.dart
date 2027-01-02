// What the question before a new stream quality promises.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/ui/session_controller.dart';
import 'package:frontend/ui/settings_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/test_credentials.dart';
import '../helpers/test_offline.dart';
import 'browse_harness.dart' show teardownTree;
import 'fake_session_controls.dart';

/// The texts of the open sheet, from top to bottom.
List<String> _sheetTexts(WidgetTester tester) => [
  for (final text in tester.widgetList<Text>(
    find.descendant(of: find.byType(BottomSheet), matching: find.byType(Text)),
  ))
    ?text.data,
];

void main() {
  _qualityTests();
}

void _qualityTests() {
  testWidgets('the question about the stream quality says what holds for '
      'everyone', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWith((_) async => prefs),
          credentialStoreTestOverride(),
          offlineModeProvider.overrideWith(() => TestOffline(true)),
          sessionControlsProvider.overrideWithValue(FakeSessionControls()),
        ],
        child: const MaterialApp(home: SettingsPage()),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Original').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('320 kbps').last);
    await tester.pumpAndSettle();

    expect(_sheetTexts(tester).take(6), [
      'Set stream quality to 320 kbps?',
      'Set as default:',
      'Kept after a restart.',
      'This session only:',
      'Ends when the app is closed.',
      'At any quality but Original, a track may take a moment to start, '
          'because the server converts it.',
    ]);
    await teardownTree(tester);
  });
}
