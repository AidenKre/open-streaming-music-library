import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/upload_review/upload_review_viewmodel.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/ui/common/cover.dart';

import '../../../helpers/duplicate_check_fixtures.dart';
import '../../../helpers/page_smoke.dart';
import '../../player/view/player_stage.dart' show longArtist, longTitle;
import 'upload_review_page_stage.dart';

void main() {
  testWidgets(
    'the review page holds in each state, at every width and size of text',
    (tester) => smokePage<UploadReviewState>(
      tester,
      page: reviewPageUnderTest(),
      states: _states,
      statusOf: (state) => state.status,
      moreWidths: const [320, 700, 1000],
      overridesFor: (state) => [
        ...reviewFakes(state),
        coverStyleProvider.overrideWithValue(.plain),
      ],
    ),
  );
}

final _states = {
  'loading': loadingReview,
  'nothing to review': emptyReview,
  'failed': failedReview,
  'ready': reviewState(canGoBack: true, canGoOn: true),
  'every message': reviewState(
    syncLine: const ServerRestoredLine(),
    notice: longTitle,
    outcome: const ReviewOutcome(text: longTitle, trackUuid: 't-9'),
    hasNewFiles: true,
    file: reviewedFile(errorText: longTitle, offersTryAgain: true),
  ),
  'both answers, long names': reviewState(
    stored: const {'title': longTitle, 'artist': longArtist},
    file: reviewedFile(
      duplicates: bannersOf([
        for (var n = 0; n < 8; n++) libraryMatchJson('t-$n', title: longTitle),
        stagedMatchJson('x', filename: '$longTitle.flac'),
      ]),
    ),
  ),
  'done': reviewState(file: reviewedFile(isDone: true, trackUuid: 't-1')),
};
