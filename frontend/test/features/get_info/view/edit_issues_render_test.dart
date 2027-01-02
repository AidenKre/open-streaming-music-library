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
  _renameTests();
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

/// The approved sheets stand lower on a phone and higher on a wide window than
/// the panels of the app do, and the app's wide one is 10 pixels wider.
void _approvedTests() {
  testWidgets('the parts of the question of one conflict stand on the sheet '
      'where the approved one has them', (tester) async {
    await _draw(
      tester,
      issueSamples['conflict']!,
      name: 'conflict',
      expectDrawn: (window) {
        final isCompact = window == compactWindow;
        final sheet = tester.getRect(find.byType(Sheet));
        final approved = isCompact
            ? const Size(370, 430)
            : const Size(550, 360);
        expect(sheet.size.width, closeTo(approved.width, 0.1));
        expect(sheet.size.height, closeTo(approved.height, 3));

        final onSheet = isCompact
            ? const {
                'Keep mine': Rect.fromLTWH(18, 250, 334, 48),
                'Take server': Rect.fromLTWH(18, 306, 334, 48),
                'Decide later': Rect.fromLTWH(18, 362, 334, 48),
              }
            : const {
                'Keep mine': Rect.fromLTWH(385.4, 272, 128.6, 48),
                'Take server': Rect.fromLTWH(224, 272, 147.4, 48),
                'Decide later': Rect.fromLTWH(53.2, 272, 156.8, 48),
              };
        expectButtonsAt(
          tester,
          onSheet.map((name, at) => MapEntry(name, at.shift(sheet.topLeft))),
        );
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

void _renameTests() {
  testWidgets('a rename that merges nothing any more is drawn as a rename', (
    tester,
  ) async {
    await _draw(
      tester,
      issueSamples['merge_not_needed']!,
      name: 'merge_not_needed',
      expectDrawn: (_) => expect(
        tester.widget<Sheet>(find.byType(Sheet)).name,
        'Rename this artist?',
      ),
    );
  });
}
