import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/scenarios/all_scenarios.dart';
import 'package:frontend/scenarios/runner.dart';
import 'package:frontend/scenarios/scenario.dart';

import '../helpers/lib_sources.dart';

Scenario _named(String name) => Scenario(
  name: name,
  open: () => const ScenarioScreen(home: SizedBox(), steps: []),
);

final _word = Provider<String>((ref) => 'real');

void main() {
  _lookupTests();
  _argumentTests();
  _registrationTests();
  _appTests();
}

void _lookupTests() {
  test('a scenario is found by its name', () {
    final all = [_named('one'), _named('two')];
    expect(scenarioNamed(all, 'two'), same(all[1]));
  });

  test('an unknown name says which name and which ones exist', () {
    expect(
      () => scenarioNamed([_named('one'), _named('two')], 'three'),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          allOf(contains('three'), contains('one'), contains('two')),
        ),
      ),
    );
  });
}

void _argumentTests() {
  test('the name is the one launch argument', () {
    expect(scenarioNameFrom(['album_ready']), 'album_ready');
  });

  test('no name, a blank one or two names are refused', () {
    for (final args in [
      <String>[],
      [''],
      ['  '],
      ['one', 'two'],
    ]) {
      expect(
        () => scenarioNameFrom(args),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('scenario'),
          ),
        ),
        reason: '$args',
      );
    }
  });
}

void _registrationTests() {
  test('registered names are unique and safe to type in a shell', () {
    final names = [for (final s in allScenarios()) s.name];
    expect(names, contains('integrations_connect'));
    expect(names.toSet(), hasLength(names.length));
    for (final name in names) {
      expect(name, matches(RegExp(r'^[a-z0-9_]+$')));
    }
  });

  test('every feature scenario file is registered', () {
    final files = [
      for (final f in Directory('lib/scenarios/features').listSync())
        f.path.substring('lib/'.length),
    ];
    expect(files, isNotEmpty);
    final index = libSources()['scenarios/all_scenarios.dart']!;
    for (final file in files) {
      expect(file, endsWith('_scenarios.dart'));
      expect(index, contains('package:frontend/$file'), reason: file);
    }
    expect(allScenarios(), isNotEmpty);
  });
}

void _appTests() {
  testWidgets('a scenario screen is shown under its overrides, styled as the '
      'app', (tester) async {
    await tester.pumpWidget(
      scenarioApp(
        ScenarioScreen(
          home: Consumer(builder: (_, ref, _) => Text(ref.watch(_word))),
          overrides: [_word.overrideWithValue('fake')],
          steps: const [],
        ),
      ),
    );
    expect(find.text('fake'), findsOneWidget);
    final app = tester.widget<MaterialApp>(find.byType(MaterialApp));
    expect(app.debugShowCheckedModeBanner, isFalse);
    expect(
      app.theme?.colorScheme,
      ThemeData(useMaterial3: true, colorSchemeSeed: Colors.indigo).colorScheme,
    );
  });
}
