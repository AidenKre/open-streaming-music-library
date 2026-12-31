import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/auth/auth_viewmodel.dart';
import 'package:frontend/features/auth/viewmodel/auth_questions.dart';
import 'package:frontend/features/settings/settings.dart';
import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:frontend/models/app/confirm_prompt.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/downloads_usage.dart';
import 'package:frontend/models/server_blocked_reason.dart';
import 'package:frontend/ui/common/confirm_prompt.dart';
import 'package:frontend/ui/design/panel_area.dart';
import 'package:frontend/ui/shell/blocked_server_page.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/osml_app.dart';
import '../../../helpers/osml_themes.dart';
import '../../../helpers/render_capture.dart';
import '../../../ui/shell/sample_app_frame.dart';
import '../../settings/view/settings_page_stage.dart';
import '../../settings/view/settings_samples.dart';
import 'auth_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _rowTests();
  _questionTests();
  _blockedTests();
}

final _accountRows = [
  settingsRow(
    'serverAndAccount.server',
    const ServerControl(address: 'music.example.net', isOnline: true),
    title: 'Server',
  ),
  settingsRow(
    'serverAndAccount.signOut',
    const ActionControl(),
    title: 'Sign out',
  ),
  settingsRow(
    'serverAndAccount.disconnect',
    const ActionControl(),
    title: 'Disconnect',
  ),
];

final _resetRow = settingsRow(
  'syncAndStorage.reset',
  const ActionControl(label: 'Reset'),
  title: 'Reset',
  subtitle: 'Deletes the data on this device',
);

/// The approved sample with the account rows. The app's About stands where the
/// drawing has a section that the app does not have yet.
SettingsState _state({required bool isWide, bool isRestored = false}) {
  final sample = approvedSettings(isWide: isWide);
  return settingsState({
    for (final section in sample.sections)
      if (section.section != .about)
        section.section: [
          ...section.rows,
          if (isRestored && section.section == .syncAndStorage) _resetRow,
        ],
    SettingsSection.serverAndAccount: _accountRows,
    SettingsSection.about: [
      settingsRow('version', const LinkControl(), title: 'Version'),
    ],
  });
}

/// Draws the Settings page in the frame in [window] as
/// `settings_<name>_<width>w_1x.png`.
Future<void> _draw(
  WidgetTester tester,
  Size window,
  String name, {
  bool isRestored = false,
  String theme = 'dark',
  ConfirmPrompt? question,
  Finder? scrolledTo,
  required void Function() expectDrawn,
}) => drawInSampleFrame(
  tester,
  openSettings(),
  page: 'settings',
  name: name,
  tab: .home,
  windows: [window],
  theme: theme,
  overrides: [
    ...settingsFakes(
      _state(isWide: window == wideWindow, isRestored: isRestored),
    ),
    navigationProvider.overrideWithBuild(
      (_, _) => const NavigationState(
        tab: .home,
        stacks: {
          .home: [OpenSettings()],
        },
      ),
    ),
  ],
  prepare: (_) async {
    if (scrolledTo != null) {
      await tester.ensureVisible(scrolledTo);
      await tester.pumpAndSettle();
    }
    if (question != null) await _ask(tester, question);
  },
  expectDrawn: (_) => expectDrawn(),
);

Future<void> _ask(WidgetTester tester, ConfirmPrompt question) async {
  unawaited(
    Navigator.of(tester.element(find.byType(Navigator).first)).push(
      ConfirmPromptRoute(
        area: PanelArea(),
        prompt: question,
        onConfirm: () {},
        onCancel: () {},
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
}

void _drop(bool isConfirmed) {}

void _rowTests() {
  testWidgets('at the foot of the wide left column the server, its state and '
      'Sign out stand where they are drawn', (tester) async {
    await _draw(
      tester,
      wideWindow,
      'account',
      expectDrawn: () {
        expectButtonsAt(tester, const {
          'Sign out': Rect.fromLTWH(40, 622, 140, 44),
        });
        expectTextsAt(tester, const {
          'music.example.net': Offset(48, 574),
          'online': Offset(64, 594),
        });
      },
    );
    await _draw(
      tester,
      wideWindow,
      'account_light',
      theme: 'light',
      expectDrawn: () => expect(buttonCalled('Sign out'), findsOneWidget),
    );
  });

  testWidgets('with large text the actions keep their words whole, and a '
      'further row stands under them', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 1.3;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final rows = [
      ..._accountRows,
      settingsRow('further', const LinkControl(), title: 'A further row'),
    ];
    await showSettings(
      tester,
      settingsState({SettingsSection.serverAndAccount: rows}),
      window: wideWindow,
    );
    final signOut = tester.getRect(buttonCalled('Sign out'));
    final disconnect = tester.getRect(buttonCalled('Disconnect'));
    expect(disconnect.top, greaterThanOrEqualTo(signOut.bottom));
    expect(
      tester.getTopLeft(find.text('A further row').first).dy,
      greaterThan(disconnect.bottom),
    );
  });

  testWidgets('on a phone the account rows close the list', (tester) async {
    await _draw(
      tester,
      compactWindow,
      'account',
      scrolledTo: buttonCalled('Disconnect'),
      expectDrawn: () {
        final server = tester.getRect(find.text('music.example.net · online'));
        final signOut = tester.getRect(buttonCalled('Sign out'));
        final disconnect = tester.getRect(buttonCalled('Disconnect'));
        expect(signOut.top - server.bottom, greaterThanOrEqualTo(6));
        expect(disconnect.top - signOut.bottom, greaterThanOrEqualTo(12));
      },
    );
  });

  testWidgets('a restored server adds the Reset row to Sync & storage', (
    tester,
  ) async {
    for (final window in [compactWindow, wideWindow]) {
      await _draw(
        tester,
        window,
        'reset_row',
        isRestored: true,
        scrolledTo: buttonCalled('Reset Reset'),
        expectDrawn: () => expect(buttonCalled('Reset Reset'), findsOneWidget),
      );
    }
  });
}

void _questionTests() {
  testWidgets('the questions of Sign out with unsent work and of Disconnect '
      'stand over the page', (tester) async {
    final questions = {
      'sign_out_question': logOutQuestion(const [
        "2 uploads that didn't finish",
      ], _drop),
      'disconnect_question': disconnectQuestion(
        const [],
        _drop,
        serverUrl: 'https://music.example.net',
        downloads: const DownloadsUsage(
          trackCount: 70,
          bytes: 352000000,
          quality: '192',
        ),
      ),
    };
    for (final MapEntry(key: name, value: question) in questions.entries) {
      for (final window in [compactWindow, wideWindow]) {
        await _draw(
          tester,
          window,
          name,
          question: question,
          expectDrawn: () =>
              expect(buttonCalled(question.confirmLabel), findsWidgets),
        );
      }
    }
  });
}

void _blockedTests() {
  testWidgets('a blocked server opened from the running app has its answers '
      'and a way back', (tester) async {
    for (final window in [compactWindow, wideWindow]) {
      await captureRenders(
        tester,
        page: 'auth',
        state: 'blocked_from_app',
        widths: [window.width],
        height: window.height,
        builder: (_) => ProviderScope(
          overrides: heldAuth(
            const AuthBlocked(ServerBlockedReason.differentServer),
            rain: true,
          ),
          child: osmlApp(osmlThemes['dark']!, const BlockedServerPage()),
        ),
        beforeCapture: (tester) async {
          await tester.pump();
          expect(buttonCalled('Back'), findsOneWidget);
          expect(tester.takeException(), isNull);
        },
      );
    }
  });
}
