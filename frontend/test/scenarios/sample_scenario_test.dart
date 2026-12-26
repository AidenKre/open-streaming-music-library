import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/scenarios/all_scenarios.dart';
import 'package:frontend/scenarios/log_lines.dart';
import 'package:frontend/ui/integrations/integrations_opt_in.dart';
import 'package:frontend/ui/integrations/integrations_page.dart';

import 'scenario_harness.dart';

Finder _key(String key) => find.byKey(Key(key));

/// What the page must show when each step's line is printed.
final _screens = <(String, String, void Function())>[
  (
    'Not connected',
    'open',
    () {
      expect(find.text('Connect Last.fm'), findsOneWidget);
      expect(_key('integrations.finish'), findsNothing);
    },
  ),
  (
    'Waiting for approval',
    'connect',
    () {
      expect(_key('integrations.finish'), findsOneWidget);
      expect(_key('integrations.message'), findsNothing);
    },
  ),
  (
    'Ready to opt in',
    'finish',
    () {
      expect(find.byType(IntegrationsOptIn), findsOneWidget);
      expect(find.text('Connected to'), findsOneWidget);
    },
  ),
  (
    'Scrobbling',
    'enable',
    () {
      expect(find.byType(IntegrationsOptIn), findsNothing);
      expect(find.text('Scrobbling to'), findsOneWidget);
    },
  ),
];

void main() {
  testWidgets('the sample scenario runs end to end', (tester) async {
    final probe = ScenarioProbe(tester)
      ..run(['integrations_connect'], allScenarios());
    for (final (i, (label, action, check)) in _screens.indexed) {
      await probe.pumpUntil(() => probe.shots.length > i);
      expect(jsonDecode(probe.shots[i].substring('SCENARIO_SHOT '.length)), {
        'label': label,
        'action': action,
      });
      expect(find.byType(IntegrationsPage), findsOneWidget);
      check();
    }
    await probe.pumpToEnd();
    expect(probe.failures, isEmpty);
    expect(probe.lines, [...probe.shots, scenarioDoneLine]);
    expect(probe.shots, hasLength(_screens.length));
  });
}
