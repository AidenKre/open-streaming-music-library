import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/scenarios/all_scenarios.dart';
import 'package:frontend/scenarios/log_lines.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/page_template.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import '../../scenarios/scenario_harness.dart';
import '../../ui/design/page_stage.dart' show compactWindow;

void main() {
  setUpAll(loadAppFonts);

  _runTests();
}

/// The colours of the page, those of a few texts that the screen shows, and how
/// many switches are off.
String _shown(WidgetTester tester) {
  final page = tester.element(find.byType(PageTemplate));
  final isLight = OsmlTheme.of(page) == OsmlTokens.light;
  int seen(String text) => find.text(text).hitTestable().evaluate().length;
  return [
    if (isLight) 'in light colours' else 'in dark colours',
    for (final text in const [
      'Dark',
      'Light',
      'Off while Battery saver is on.',
      'Off while Reduce motion is on.',
    ])
      if (seen(text) > 0) text,
    '${seen('Off')} off',
  ].join(', ');
}

void _runTests() {
  testWidgets('the scripted run of Appearance changes the theme and each '
      'switch, and opens the themes', (tester) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = compactWindow;
    addTearDown(tester.view.reset);
    final shown = <String>[];
    final probe = ScenarioProbe(tester);
    probe.onLine = (line) {
      if (line.startsWith('SCENARIO_SHOT ')) shown.add(_shown(tester));
    };

    probe.run(['settings_appearance'], allScenarios());
    await probe.pumpToEnd();

    expect(probe.lines.last, scenarioDoneLine);
    expect(shown, [
      'in dark colours, Dark, 2 off',
      'in light colours, Light, 2 off',
      'in light colours, Light, 3 off',
      'in light colours, Light, Off while Battery saver is on., 2 off',
      'in light colours, Light, Off while Reduce motion is on., 1 off',
      'in light colours, Dark, Light, 0 off',
    ]);
  });
}
