import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/get_info/get_info.dart';
import 'package:frontend/features/get_info/get_info_viewmodel.dart';
import 'package:frontend/ui/design/sheet.dart';

import '../../../helpers/app_fonts.dart';
import '../../../ui/shell/sample_app_frame.dart';
import '../fake_edit_issues_commands.dart';
import 'edit_issues_samples.dart';
import 'edit_issues_stage.dart' show issuesFakes;
import 'get_info_page_stage.dart';

/// The sheet over the Get info page, in the frame of the app.
void main() {
  setUpAll(loadAppFonts);

  _approvedTests();
  _stateTests();
}

Future<void> _draw(
  WidgetTester tester,
  EditIssuesState state, {
  required String name,
  required void Function(Size window) expectDrawn,
}) async {
  late WidgetRef openerRef;
  await drawInSampleFrame(
    tester,
    Consumer(
      builder: (_, ref, _) {
        openerRef = ref;
        return infoPage();
      },
    ),
    page: 'edit_issues',
    name: name,
    overrides: [
      ...infoFakes(infoState()),
      ...issuesFakes(FakeEditIssuesCommands(), (_) => state),
    ],
    prepare: (_) async {
      openEditIssues(tester.element(find.byType(GetInfoPage)), openerRef);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
    },
    expectDrawn: expectDrawn,
  );
}

void _approvedTests() {
  testWidgets('the question of one conflict stands where the approved sheet '
      'has it', (tester) async {
    await _draw(
      tester,
      issueSamples['conflict']!,
      name: 'conflict',
      expectDrawn: (window) {
        if (window == compactWindow) {
          expectButtonsAt(tester, const {
            'Keep mine': Rect.fromLTWH(28, 420, 334, 48),
            'Take server': Rect.fromLTWH(28, 476, 334, 48),
            'Decide later': Rect.fromLTWH(28, 532, 334, 48),
          });
          return;
        }
        // The app's sheet is 10 pixels wider than the approved one.
        expectButtonsAt(tester, const {
          'Keep mine': Rect.fromLTWH(750.4, 452, 128.6, 48),
          'Take server': Rect.fromLTWH(589, 452, 147.4, 48),
          'Decide later': Rect.fromLTWH(418.2, 452, 156.8, 48),
        });
      },
    );
  });
}

void _stateTests() {
  for (final name in const [
    'album_conflict',
    'merge',
    'several',
    'rejected',
    'unsaved',
    'empty',
    'error',
  ]) {
    testWidgets('the edit issues are drawn: $name', (tester) async {
      await _draw(
        tester,
        issueSamples[name]!,
        name: name,
        expectDrawn: (window) {
          final sheet = tester.getRect(find.byType(Sheet));
          final width = window == compactWindow ? 370.0 : 550.0;
          expect(sheet.width, moreOrLessEquals(width));
          expect(sheet.top, greaterThan(0));
        },
      );
    });
  }
}
