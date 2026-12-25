import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/scenarios/all_scenarios.dart';
import 'package:frontend/scenarios/log_lines.dart';
import 'package:frontend/ui/design/sheet.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/typed_parts.dart';
import '../../scenarios/scenario_harness.dart';
import '../../ui/design/panel_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _runTests();
}

/// The first artist, album and track on the screen, or the menu that is open.
String _shown(WidgetTester tester) {
  if (find.byType(Sheet).evaluate().isNotEmpty) {
    return 'the menu of ${spokenOnOpening()}';
  }
  final spoken = spokenLabels(tester);
  return [
    for (final start in ['Artist, ', 'Album, ', 'Night Drive', 'Salt Line'])
      ?spoken.where((it) => it.startsWith(start)).firstOrNull,
  ].join('; ');
}

/// What the page shows at each shot of the scenario [name], in a window that is
/// high enough for all sections.
Future<List<String>> _shots(WidgetTester tester, String name) async {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = const Size(390, 1600);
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
  testWidgets('the scripted run shows the four sections, plays another track, '
      'narrows them to the downloaded ones and opens the menu of an album', (
    tester,
  ) async {
    final [page, other, downloaded, menu] = await _shots(
      tester,
      'recently_played_page',
    );
    expect(page, startsWith('Artist, Mira Velde, 9 plays'));
    expect(page, contains('Album, Salt and Signal'));
    expect(page, matches(RegExp('Night Drive[^;]*Playing')));
    expect(page, matches(RegExp('Salt Line[^;]*5:59')));
    expect(other, matches(RegExp('Salt Line[^;]*Playing')));
    expect(other, isNot(matches(RegExp('Night Drive[^;]*Playing'))));
    expect(downloaded, isNot(contains('Night Drive')));
    expect(menu, contains('Salt and Signal'));
  });

  testWidgets('the scripted runs of all albums and all tracks filter, play and '
      'open a menu', (tester) async {
    final [all, downloaded] = await _shots(tester, 'recently_played_albums');
    expect(all, startsWith('Album, Salt and Signal'));
    expect(downloaded, startsWith('Album, '));

    final [tracks, other, menu] = await _shots(
      tester,
      'recently_played_tracks',
    );
    expect(tracks, matches(RegExp('Night Drive[^;]*Playing')));
    expect(other, matches(RegExp('Salt Line[^;]*Playing')));
    expect(menu, contains('Night Drive'));
  });

  testWidgets('the scripted run offline begins with what is on the device', (
    tester,
  ) async {
    final [device, everything] = await _shots(
      tester,
      'recently_played_offline',
    );
    expect(device, startsWith('Artist, '));
    expect(device, isNot(contains('Night Drive')));
    expect(everything, contains('Night Drive'));
  });
}
