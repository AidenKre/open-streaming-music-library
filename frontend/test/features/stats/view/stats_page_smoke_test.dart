import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/stats/stats.dart';
import 'package:frontend/features/stats/stats_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/condition_texts.dart';

import '../../../helpers/page_smoke.dart';
import 'stats_page_stage.dart';
import 'stats_samples.dart';

void main() {
  testWidgets(
    'the statistics page holds in each state, at every width and size of text',
    (tester) => smokePage<StatsState>(
      tester,
      page: const StatsPage(),
      states: _states,
      statusOf: (state) => state.status,
      moreWidths: const [320, 600, 1000],
      overridesFor: statsFakes,
    ),
  );
}

const _longWeek = StatsPeriod(
  title: '28 Dec 2026 - 3 Jan 2027',
  shortTitle: '28 Dec-3 Jan',
  canGoNext: true,
  canGoToCurrent: true,
);

final _states = {
  'loading': statsState(status: const LoadingStatus()),
  'loading all time': statsState(
    status: const LoadingStatus(),
    frame: .allTime,
    period: null,
  ),
  'no listens': statsState(
    status: const EmptyStatus(message: noListensMessage),
  ),
  'failed': statsState(
    status: const ErrorStatus(message: statsLoadFailedMessage, canRetry: true),
  ),
  ...approvedStats,
  'a heavy day': heavyDay,
  'long names and long numbers': statsState(
    period: _longWeek,
    syncLine: const SyncFailedLine(),
    note: '$historyNotSyncedMessage The server does not know this device.',
    numbers: numbersOf(
      threeDays,
      totals: const [
        StatsTotal('Listening time', '99 d 23 h'),
        StatsTotal('Qualified plays', '1,204,310'),
        StatsTotal('Unique tracks', '104,310'),
        StatsTotal('Active hours', '24'),
      ],
    ),
  ),
  'many years': statsState(
    frame: .allTime,
    period: null,
    numbers: numbersOf(
      chartOf(
        [
          for (var year = 1996; year <= 2026; year++)
            statsBar('$year', '104.5', 0.52),
        ],
        title: 'Days per year',
        scale: const ['0', '100', '200'],
      ),
      since: 'Since 14 Mar 1996',
    ),
  ),
};
