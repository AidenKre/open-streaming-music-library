import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/player/player.dart';
import 'package:frontend/scenarios/all_scenarios.dart';
import 'package:frontend/scenarios/log_lines.dart';
import 'package:frontend/ui/design/slider.dart';

import '../../helpers/app_fonts.dart';
import '../../scenarios/scenario_harness.dart';
import '../../ui/design/buttons.dart' show buttonNamed;
import '../../ui/design/page_stage.dart' show compactWindow;
import 'view/player_stage.dart' show playerButton;

void main() {
  setUpAll(loadAppFonts);

  _runTests();
}

/// What the page says of the track, whether the slider has a position, and what
/// the play button does.
String _shown(WidgetTester tester) {
  final format = tester.widgetList<Text>(
    find.textContaining(RegExp('kHz|kbps')),
  );
  final artist = tester.widgetList<Text>(find.textContaining('  ·  '));
  return [
    ...artist.map((text) => text.data).whereType<String>().take(1),
    ...format.map((text) => text.data),
    if (tester.widget<Slider>(find.byType(Slider)).value == null) 'no position',
    for (final label in ['Play', 'Pause'])
      if (_isShown(playerButton(label))) label,
    if (_isShown(buttonNamed('More actions'))) 'menu',
  ].join(', ');
}

bool _isShown(Finder button) => find
    .descendant(of: find.byType(PlayerPage), matching: button)
    .evaluate()
    .isNotEmpty;

Future<List<String>> _shots(WidgetTester tester, String name) async {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = compactWindow;
  addTearDown(tester.view.reset);
  final shots = <String>[];
  final probe = ScenarioProbe(tester);
  probe.onLine = (line) {
    if (line.startsWith('SCENARIO_SHOT ')) shots.add(_shown(tester));
  };
  probe.run([name], allScenarios());
  await probe.pumpToEnd();
  expect(probe.lines.last, scenarioDoneLine);
  return shots;
}

void _runTests() {
  testWidgets('the run player_page plays, pauses, skips to an added track and '
      'loads it', (tester) async {
    expect(await _shots(tester, 'player_page'), [
      'Mira Velde  ·  Salt and Signal, FLAC · 44.1 kHz, Pause, menu',
      'Mira Velde  ·  Salt and Signal, FLAC · 44.1 kHz, Play, menu',
      'Halcyon Pier  ·  Glass Harbour, Downloaded copy · 192 kbps, '
          'no position, Pause, menu',
      'Halcyon Pier  ·  Glass Harbour, Downloaded copy · 192 kbps, Pause, '
          'menu',
    ]);
  });

  testWidgets('the run player_nothing_playing shows the page without a track', (
    tester,
  ) async {
    expect(await _shots(tester, 'player_nothing_playing'), [
      'no position, Play',
    ]);
  });
}
