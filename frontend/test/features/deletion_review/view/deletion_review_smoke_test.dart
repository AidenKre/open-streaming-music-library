import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/deletion_review/deletion_review_viewmodel.dart';
import 'package:frontend/features/deletion_review/view/deletion_review_sheet.dart';

import '../../../helpers/fake_deletion_review_commands.dart';
import '../../../helpers/page_smoke.dart';
import 'deletion_review_samples.dart';
import 'deletion_review_stage.dart';

void main() {
  _smokeTests();
}

void _smokeTests() {
  testWidgets(
    'the deletion review holds in each state, at every width and size of text',
    (tester) => smokePage<DeletionReviewState>(
      tester,
      page: Align(child: DeletionReviewSheet(shownRequest)),
      states: reviewSamples,
      // A review is never empty: it closes with its last track.
      statusOf: null,
      overridesFor: (state) =>
          reviewFakes(FakeDeletionReviewCommands(), (_) => state),
    ),
  );
}
