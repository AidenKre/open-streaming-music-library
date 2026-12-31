import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/stats/stats.dart';
import 'package:frontend/features/stats/stats_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/sync_line.dart';

import '../../../helpers/page_smoke.dart';
import 'ranking_samples.dart';

void main() {
  testWidgets('the ranking page draws each of its states', (tester) async {
    await smokePage<RankingState>(
      tester,
      page: RankingPage(samplePage),
      statusOf: (state) => state.status,
      states: {
        'loading': rankingState(
          status: const LoadingStatus(),
          summary: 'Tracks played in November 2026',
        ),
        'empty': rankingState(
          status: const EmptyStatus(message: noListensInPeriodMessage),
          canPlay: false,
        ),
        'error': rankingState(
          status: const ErrorStatus(
            message: statsLoadFailedMessage,
            canRetry: true,
          ),
          summary: 'Tracks played in November 2026',
          canPlay: false,
        ),
        'ready': rankingState(),
        'loading more': rankingState(moreStatus: const LoadingStatus()),
        'more failed': rankingState(
          moreStatus: const ErrorStatus(
            message: rankingRowsFailedMessage,
            canRetry: true,
          ),
          syncLine: const SyncFailedLine(),
        ),
        'offline': rankingState(
          rows: [
            rankingRow(1, 'Salt Line', plays: 2, canPlay: false),
            rankingRow(2, 'Night Drive', plays: 1, isGone: true),
          ],
          canPlay: false,
          playOffReason: 'Nothing here plays offline.',
          isOffline: true,
        ),
      },
      overridesFor: (state) => [...rankingFakes(state), ...plainCovers],
      moreWidths: const [320, 600, 1000],
    );
  });
}
