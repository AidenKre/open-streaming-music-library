import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/duplicates/duplicates.dart';
import 'package:frontend/features/duplicates/duplicates_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/duplicates_header.dart';

import '../../../helpers/page_smoke.dart';
import 'duplicates_page_stage.dart';

const _long =
    'A very long title of a recording that has more words than any line has '
    'room for';

void main() {
  testWidgets('the page holds in every state at every width and text size', (
    tester,
  ) async {
    await smokePage<(DuplicatesState, CopyActionsState)>(
      tester,
      page: const DuplicatesPage(),
      states: _states,
      statusOf: (shown) => shown.$1.status,
      overridesFor: (shown) => duplicatesFakes(shown.$1, shown.$2),
      moreWidths: const [320, 1000],
    );
  });
}

final _states = <String, (DuplicatesState, CopyActionsState)>{
  'ready': (duplicatesState(), copyState(previewed: 'a')),
  'loading': (
    duplicatesState(
      status: const LoadingStatus(),
      summaryStatus: const LoadingStatus(),
      header: null,
    ),
    copyState(),
  ),
  'empty': (
    duplicatesState(
      status: const EmptyStatus(message: 'No pairs to review'),
      openCount: 0,
    ),
    copyState(),
  ),
  'error': (
    duplicatesState(
      status: const ErrorStatus(message: _long, canRetry: true),
      header: null,
    ),
    copyState(),
  ),
  'deleting': (
    duplicatesState(),
    copyState(
      previewed: 'b',
      status: .failed,
      canDelete: false,
      deleteStatus:
          'Checking with the server: the answer was lost. It will not be sent '
          'again until the answer is known.',
    ),
  ),
  'long words and large counts': (
    duplicatesState(
      syncLine: const SyncRefusedLine(_long),
      header: const DuplicatesHeader(
        toolMissing: _long,
        scanLine: 'Checked 999,999 of 1,000,000 tracks',
        notes: [_long, _long],
        outcome: _long,
      ),
      openCount: 999999,
      dismissedCount: 999999,
      position: 999999,
      moreStatus: const ErrorStatus(message: _long, canRetry: true),
      pair: approvedPair(
        a: approvedCopy(
          'a',
          title: _long,
          artist: _long,
          format: 'FLAC',
          bitrate: '900 kbps',
          added: '3 Dec 2026',
          differences: const [DuplicateFact(label: 'Album', value: _long)],
          fileProblem: _long,
        ),
      ),
    ),
    copyState(trackB: libraryCopy('b', size: null, bitDepth: null)),
  ),
  'a copy without Edit tags': (duplicatesState(), copyState(hasTrackB: false)),
  'summary failed': (
    duplicatesState(
      summaryStatus: const ErrorStatus(message: _long, canRetry: true),
      header: null,
      syncLine: const ServerRestoredLine(),
    ),
    copyState(offersDelete: false),
  ),
};
