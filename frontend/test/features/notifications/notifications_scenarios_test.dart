import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/notifications/notifications.dart';
import 'package:frontend/scenarios/all_scenarios.dart';
import 'package:frontend/scenarios/log_lines.dart';
import 'package:frontend/ui/design/more_notices_row.dart';
import 'package:frontend/ui/design/notice_banner.dart';
import 'package:frontend/ui/design/sheet.dart';

import '../../scenarios/scenario_harness.dart';
import '../../ui/design/buttons.dart' show buttonNamed;
import '../../ui/design/panel_stage.dart' show compactWindow;

void main() {
  _runTests();
}

/// The bell's number, the banner and the row below it, and the pop-up.
String _shown(WidgetTester tester) {
  final bell = tester.widget<Bell>(find.byType(Bell, skipOffstage: false));
  final banner = tester.widgetList<NoticeBanner>(find.byType(NoticeBanner));
  final more = tester.widgetList<MoreNoticesRow>(find.byType(MoreNoticesRow));
  return [
    'bell ${bell.count}',
    for (final it in banner) it.title,
    for (final it in more) '+${it.count}',
    if (find.byType(Sheet).evaluate().isNotEmpty)
      'pop-up with ${buttonNamed('Review').evaluate().length} to review',
  ].join(', ');
}

void _runTests() {
  testWidgets('the notifications scenario shows each state of the bell, the '
      'banners and the pop-up', (tester) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = compactWindow;
    addTearDown(tester.view.reset);
    final shown = <String>[];
    final probe = ScenarioProbe(tester);
    probe.onLine = (line) {
      if (line.startsWith('SCENARIO_SHOT ')) shown.add(_shown(tester));
    };
    probe.run(['notifications'], allScenarios());
    // Ten steps hold longer than the usual bound.
    await probe.pumpUntil(() => probe.finished, maxMs: 40000);

    expect(probe.lines.last, scenarioDoneLine);
    expect(shown, [
      'bell null',
      'bell 1, Offline',
      'bell 3, 2 edits in conflict, +2',
      'bell 1, Uploading Night Glass',
      'bell 1',
      'bell 3, 2 edits in conflict, +2, pop-up with 3 to review',
      'bell 3, 2 edits in conflict, +1, pop-up with 2 to review',
      'bell 2, 2 edits in conflict, +1',
      'bell 2, 2 edits in conflict, +1, pop-up with 2 to review',
      'bell 2, 2 edits in conflict, +1',
    ]);
  });
}
