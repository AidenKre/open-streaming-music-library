import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/deletion_review/deletion_review.dart';
import 'package:frontend/ui/design/page_spec.dart';
import 'package:frontend/ui/design/page_template.dart';
import 'package:frontend/ui/design/sheet.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/fake_deletion_review_commands.dart';
import '../../../ui/shell/sample_app_frame.dart';
import 'deletion_review_samples.dart';
import 'deletion_review_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _stateTests();
}

const _page = PageTemplate(
  PageSpec(
    exit: .back,
    title: PageTitle('Manage library', kind: .item),
    body: [],
  ),
);

void _stateTests() {
  for (final MapEntry(key: name, value: state) in reviewSamples.entries) {
    testWidgets('the deletion review is drawn: $name', (tester) async {
      late WidgetRef openerRef;
      await drawInSampleFrame(
        tester,
        Consumer(
          builder: (_, ref, _) {
            openerRef = ref;
            return _page;
          },
        ),
        page: 'deletion_review',
        name: name,
        overrides: reviewFakes(FakeDeletionReviewCommands(), (_) => state),
        prepare: (_) async {
          openDeletionReview(shownRequest)(
            tester.element(find.byWidget(_page)),
            openerRef,
          );
          await tester.pump();
          await tester.pump(const Duration(seconds: 1));
        },
        expectDrawn: (window) {
          final sheet = tester.getRect(find.byType(Sheet));
          final width = window.width == 390 ? 370.0 : 550.0;
          expect(sheet.width, moreOrLessEquals(width));
          expect(sheet.top, greaterThan(0));
        },
      );
    });
  }
}
