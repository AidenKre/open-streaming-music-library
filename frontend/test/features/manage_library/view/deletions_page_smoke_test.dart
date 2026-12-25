import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/manage_library/deletions_viewmodel.dart';
import 'package:frontend/features/manage_library/manage_library.dart';
import 'package:frontend/models/app/load_status.dart';

import '../../../helpers/page_smoke.dart';
import '../../player/view/player_stage.dart' show longArtist, longTitle;
import 'deletions_page_stage.dart';

void main() {
  testWidgets(
    'the Deletions page holds in each state, at every width and size of text',
    (tester) => smokePage<DeletionsState>(
      tester,
      page: const DeletionsPage(),
      states: _states,
      statusOf: (state) => state.status,
      moreWidths: const [320, 1000],
      overridesFor: deletionsFakes,
    ),
  );
}

const _failed = ErrorStatus(message: 'It broke.', canRetry: true);

final _states = {
  'loading': deletionsState(status: const LoadingStatus()),
  'empty': deletionsState(
    status: const EmptyStatus(message: 'No deletions yet.'),
  ),
  'error': deletionsState(status: _failed),
  'approved': approvedDeletions,
  'only in the first part': deletionsState(
    unfinished: [runningDeletion, refusedDeletion, unknownDeletion],
  ),
  'opened': deletionsState(
    receipts: [
      openedRow(approvedReceipts[1], mixedDetails),
      openedRow(
        approvedReceipts[2],
        DeletionDetails(status: const LoadingStatus()),
      ),
      openedRow(approvedReceipts[3], DeletionDetails(status: _failed)),
    ],
    moreStatus: _failed,
    hasMore: true,
  ),
  'long names': deletionsState(
    unfinished: [
      openedRow(
        deletionRow(
          'a',
          status:
              'Checking with the server: the answer was lost. It will not be '
              'sent again until the answer is known.',
          names: '$longTitle, $longTitle, $longTitle',
          count: '12,345 tracks',
          needsAttention: true,
          offersDismiss: true,
        ),
        DeletionDetails(
          status: const ReadyStatus(),
          tracks: const [
            DeletionTrack(
              id: 'a',
              title: longTitle,
              artist: longArtist,
              outcomeText: null,
              wasNotDeleted: true,
            ),
            DeletionTrack(
              id: 'b',
              title: null,
              artist: null,
              outcomeText: null,
              wasNotDeleted: false,
            ),
          ],
        ),
      ),
    ],
  ),
};
