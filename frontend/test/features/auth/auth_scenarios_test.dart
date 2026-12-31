import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/scenarios/all_scenarios.dart';
import 'package:frontend/scenarios/log_lines.dart';
import 'package:frontend/ui/design/display.dart';
import 'package:frontend/ui/design/text_field.dart';

import '../../helpers/app_fonts.dart';
import '../../scenarios/scenario_harness.dart';

void main() {
  setUpAll(loadAppFonts);

  _connectTests();
  _signInTests();
  _stateTests();
}

/// The texts on the screen that have what [pattern] says, and the errors of the
/// fields, at each shot of the scenario [name].
Future<List<String>> _shots(
  WidgetTester tester,
  String name, {
  required String pattern,
}) async {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = const Size(390, 844);
  addTearDown(tester.view.reset);
  final shots = <String>[];
  final probe = ScenarioProbe(tester);
  probe.onLine = (line) {
    if (!line.startsWith('SCENARIO_SHOT ')) return;
    shots.add(
      [
        ...tester
            .widgetList<Display>(find.byType(Display))
            .map((title) => title.text)
            .where(RegExp(pattern).hasMatch),
        ...tester
            .widgetList<Text>(find.byType(Text))
            .map((text) => text.data ?? '')
            .where(RegExp(pattern).hasMatch),
        ...tester
            .widgetList<TextField>(find.byType(TextField))
            .map((field) => field.error)
            .nonNulls,
      ].join('; '),
    );
  };
  probe.run([name], allScenarios());
  await probe.pumpToEnd();
  expect(probe.lines.last, scenarioDoneLine);
  return shots;
}

void _connectTests() {
  testWidgets('the scripted runs of the connect page show a refused address, '
      'the sign-in page and an answered address', (tester) async {
    const pattern = '^Reachable|^Last signed in|^This server stores';
    final shots = await _shots(tester, 'auth_connect', pattern: pattern);
    expect(shots, [
      'Last signed in 3 Dec; Last signed in 12 Oct',
      'Last signed in 3 Dec; Last signed in 12 Oct; '
          'Use an https:// address. http:// works only for a server on this '
          'computer.',
      'This server stores your music and records what you play.',
    ]);
    await tester.pumpWidget(const SizedBox());
    expect(await _shots(tester, 'auth_answered', pattern: pattern), [
      'Reachable; Last signed in 3 Dec; Last signed in 12 Oct',
    ]);
  });
}

void _signInTests() {
  testWidgets('the scripted run of sign in shows a refused password and the '
      'page for a new account', (tester) async {
    final shots = await _shots(
      tester,
      'auth_sign_in',
      pattern: '^An account on',
    );
    expect(shots, [
      '',
      'Wrong username or password.',
      'An account on https://music.example.net.',
    ]);
  });

  testWidgets('the scripted runs of a new account show differing passwords, '
      'and a server that accepts none', (tester) async {
    expect(await _shots(tester, 'auth_create_account', pattern: '^Your '), [
      'Your library and downloads stay yours.',
      'Your library and downloads stay yours.; The passwords do not match.',
    ]);
    await tester.pumpWidget(const SizedBox());
    expect(
      await _shots(tester, 'auth_closed', pattern: '^This server is not'),
      [
        'This server is not accepting new accounts. '
            'Ask the person who runs it.',
      ],
    );
  });
}

void _stateTests() {
  testWidgets('the scripted runs of the states around sign-in lead from each '
      'to where its button leads', (tester) async {
    const pattern =
        '^(Sign-in not read|Update needed|Reset and disconnect.|Reset incomplete'
        r'|Signed out|Different server|Reset for this server.|Sign in)$';
    Future<List<String>> run(String name) async {
      final shots = await _shots(tester, name, pattern: pattern);
      await tester.pumpWidget(const SizedBox());
      return shots;
    }

    expect(await run('auth_unreadable'), ['Sign-in not read', 'Sign in']);
    expect(await run('auth_old_data'), [
      'Reset and disconnect?',
      'Reset and disconnect?; Reset and disconnect?',
      'Reset incomplete',
    ]);
    expect(await run('auth_new_data'), ['Update needed']);
    expect(await run('auth_signed_out'), ['Signed out', 'Sign in']);
    expect(await run('auth_other_server'), [
      'Different server',
      'Different server; Reset for this server?',
    ]);
  });
}
