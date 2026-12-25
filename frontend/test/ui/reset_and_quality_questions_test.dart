// What the questions before a reset and before a new stream quality promise.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/ui/session_controller.dart';
import 'package:frontend/ui/settings_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/signed_in_app.dart';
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
  _resetTests();
  _qualityTests();
}

void _resetTests() {
  testWidgets('before another person signs in, all that a reset deletes is '
      'named, as before another server, and what was never sent', (
    tester,
  ) async {
    const deleted =
        'resets this device: the local library, downloads, queue and settings '
        'are deleted.';
    for (final (ask, body) in [
      (
        (FakeSessionControls session) => session.askUserSwitch('bob'),
        "This device holds another account's data. Signing in as bob $deleted",
      ),
      (
        (FakeSessionControls session) => session.askServerSwitch('http://b'),
        'The server at http://b is not the one this library belongs to. '
            'Connecting $deleted',
      ),
    ]) {
      final session = FakeSessionControls(phase: SessionPhase.logIn)
        ..serverUrl = 'http://a'
        ..lossSummaries = ['3 unsent plays', '2 unsent edits'];
      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [sessionControlsProvider.overrideWithValue(session)],
          child: MaterialApp(home: signInGate()),
        ),
      );
      ask(session);
      await tester.pumpAndSettle();

      expect(_sheetTexts(tester).sublist(1, 3), [
        body,
        'These will be lost:\n3 unsent plays\n2 unsent edits',
      ]);
      await teardownTree(tester);
    }
  });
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
