import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/manage_library/manage_library.dart';
import 'package:frontend/features/manage_library/manage_library_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/load_status.dart';

import '../../../helpers/app_fonts.dart';
import '../../../ui/design/buttons.dart' show buttonNamed;
import '../../../ui/shell/sample_app_frame.dart';
import 'manage_library_page_stage.dart';
import 'manage_library_render_stage.dart';

/// The page in the frame of the app, with the sample content of the approved
/// pages.
void main() {
  setUpAll(loadAppFonts);

  _approvedTests();
  _stateTests();
}

Future<void> _draw(
  WidgetTester tester,
  ManageLibraryState state, {
  required String name,
  required void Function(Size window) expectDrawn,
}) => drawAboveSettings(
  tester,
  const ManageLibraryPage(),
  destination: const OpenManageLibrary(),
  page: 'manage_library',
  name: name,
  overrides: manageFakes(state),
  expectDrawn: expectDrawn,
);

void _approvedTests() {
  testWidgets('the Manage library page with three picks stands where the '
      'approved pages have it', (tester) async {
    await _draw(
      tester,
      approvedManage,
      name: 'picked',
      expectDrawn: (window) {
        if (window == compactWindow) {
          expectButtonsAt(tester, const {
            'Back': Rect.fromLTWH(10, 4, 95.8, 44),
          });
          expectTextsAt(tester, const {readyText: Offset(18, 108)});
        } else {
          expectButtonsAt(tester, const {
            'Back': Rect.fromLTWH(40, 72, 103.6, 44),
            'Deletion history': Rect.fromLTWH(984, 130, 232, 44),
          });
          expectTextsAt(tester, const {readyText: Offset(48, 143)});
        }
        for (final (title, facts) in const [
          ('Salt Line', '24 MB  ·  3:21'),
          ('Night Drive', '30 MB  ·  4:12'),
          ('Velvet Notes', '20 MB  ·  2:43'),
        ]) {
          expect(linesReading(tester, title), isNotEmpty);
          expect(linesReading(tester, facts), hasLength(1));
        }
        expect(find.text('3 selected').hitTestable(), findsOneWidget);
      },
    );
  });
}

void _stateTests() {
  for (final (name, state, shown) in [
    ('ready', manageState(), 'Salt Line'),
    (
      'turned_off',
      manageState(
        picked: approvedPicks,
        deletionText: turnedOffText,
        canCheckAgain: true,
      ),
      turnedOffText,
    ),
    ('loading', manageState(status: const LoadingStatus()), readyText),
    (
      'empty',
      manageState(status: const EmptyStatus(message: 'Your library is empty.')),
      'Your library is empty.',
    ),
    (
      'error',
      manageState(
        status: const ErrorStatus(
          message: "Couldn't load your library.",
          canRetry: true,
        ),
      ),
      "Couldn't load your library.",
    ),
  ]) {
    testWidgets('the Manage library page is drawn in the state "$name"', (
      tester,
    ) async {
      await _draw(
        tester,
        state,
        name: name,
        expectDrawn: (_) {
          expect(find.text(shown).hitTestable(), findsWidgets);
          expect(buttonNamed('Deletion history').hitTestable(), findsOneWidget);
        },
      );
    });
  }
}
