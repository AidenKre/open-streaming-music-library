import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/manage_library/deletions_viewmodel.dart';
import 'package:frontend/features/manage_library/manage_library.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/load_status.dart';

import '../../../helpers/app_fonts.dart';
import '../../../ui/common/approved_job_rows.dart';
import '../../../ui/shell/sample_app_frame.dart';
import 'deletions_page_stage.dart';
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
  DeletionsState state, {
  required String name,
  required void Function(Size window) expectDrawn,
}) => drawAboveSettings(
  tester,
  const DeletionsPage(),
  destination: const OpenDeletionJobs(),
  page: 'deletions',
  name: name,
  overrides: deletionsFakes(state),
  expectDrawn: expectDrawn,
);

void _approvedTests() {
  testWidgets('the Deletions page stands where the approved pages have it', (
    tester,
  ) async {
    await _draw(
      tester,
      approvedDeletions,
      name: 'approved',
      expectDrawn: (window) {
        final approved = approvedJobs.singleWhere(
          (page) => page.name == 'deletions' && page.screen == window,
        );
        for (final job in approved.jobs) {
          expectTextsAt(tester, job.lines);
          expectButtonsAt(tester, {
            for (final (:label, isMain: _, :at) in job.buttons) label: at,
          });
        }
        if (window == compactWindow) {
          expectTextsAt(tester, const {
            '1 running  ·  5 receipts': Offset(18, 108),
            'DELETING': Offset(16, 140),
            'RECEIPTS': Offset(16, 248),
          });
        } else {
          expectTextsAt(tester, const {
            '1 running  ·  5 receipts': Offset(48, 143),
            'DELETING': Offset(50, 190),
            'RECEIPTS': Offset(50, 306),
          });
          expectButtonsAt(tester, const {
            'Load more': Rect.fromLTWH(48, 664, 180, 44),
          });
        }
      },
    );
  });
}

void _stateTests() {
  final [first, partial, ...rest] = approvedReceipts;
  for (final (name, state, shown) in [
    (
      'unfinished',
      deletionsState(
        unfinished: [runningDeletion, refusedDeletion, unknownDeletion],
      ),
      'Status unknown  ·  2 tracks',
    ),
    (
      'opened',
      deletionsState(
        receipts: [first, openedRow(partial, mixedDetails), ...rest],
      ),
      'Distant Road',
    ),
    (
      'unread',
      deletionsState(
        receipts: [
          first,
          openedRow(
            partial,
            DeletionDetails(
              status: const ErrorStatus(
                message: "Couldn't load the tracks of this deletion.",
                canRetry: true,
              ),
            ),
          ),
          ...rest,
        ],
      ),
      "Couldn't load the tracks of this deletion.",
    ),
    (
      'empty',
      deletionsState(status: const EmptyStatus(message: 'No deletions yet.')),
      'No deletions yet.',
    ),
    (
      'failed',
      deletionsState(
        status: const ErrorStatus(
          message: "Couldn't load your deletion history.",
          canRetry: true,
        ),
      ),
      "Couldn't load your deletion history.",
    ),
  ]) {
    testWidgets('the Deletions page is drawn in the state "$name"', (
      tester,
    ) async {
      await _draw(
        tester,
        state,
        name: name,
        expectDrawn: (_) =>
            expect(linesReading(tester, shown), isNotEmpty, reason: shown),
      );
    });
  }
}
