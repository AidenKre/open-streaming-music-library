import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/stats/stats.dart';
import 'package:frontend/features/stats/stats_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/item_kind.dart';
import 'package:frontend/models/listening_stats.dart';
import 'package:frontend/scenarios/fakes/stats_fakes.dart';
import 'package:frontend/scenarios/scenario.dart';
import 'package:frontend/ui/shell/destination_switch.dart';

/// The statistics page with its real view model, over made-up listening.
///
/// - `stats_periods`: this month, today, the day two before that, the last
///   week, the last year and all time.
/// - `stats_none`: before the first listen.
/// - `stats_failed`: numbers that cannot be read, and then can.
/// - `stats_sync`: a refresh whose library sync fails, and a later sync that
///   ends well.
/// - `stats_offline`: offline, with listens that are not uploaded yet.
/// - `stats_picker`: the picker of a month, a week and a year, turned, picked
///   from and closed.
/// - `ranking_tracks`: the ranking of a month, its later rows, another month
///   and all time.
/// - `ranking_artists` and `ranking_albums`: the other two rankings, played.
/// - `ranking_failed`: a ranking that cannot be read, and then can.
/// - `ranking_more_failed`: later rows that cannot be read, and then can.
/// - `ranking_none`: before the first listen.
/// - `ranking_offline`: offline, where nothing can play.
List<Scenario> statsScenarios() => const [
  Scenario(name: 'stats_periods', open: _periods),
  Scenario(name: 'stats_none', open: _none),
  Scenario(name: 'stats_failed', open: _failed),
  Scenario(name: 'stats_sync', open: _sync),
  Scenario(name: 'stats_offline', open: _offline),
  Scenario(name: 'stats_picker', open: _picker),
  Scenario(name: 'ranking_tracks', open: _rankedTracks),
  Scenario(name: 'ranking_artists', open: _rankedArtists),
  Scenario(name: 'ranking_albums', open: _rankedAlbums),
  Scenario(name: 'ranking_failed', open: _rankingFailed),
  Scenario(name: 'ranking_more_failed', open: _rankingMoreFailed),
  Scenario(name: 'ranking_none', open: _rankingNone),
  Scenario(name: 'ranking_offline', open: _rankingOffline),
];

typedef _Press = void Function(StatsCommands commands);

/// The page over [stats], first as it opens, and then after each of [then].
ScenarioScreen _screen(
  ScenarioStats stats, {
  required String label,
  List<({String label, String action, _Press press})> then = const [],
}) {
  late WidgetRef ref;
  return ScenarioScreen(
    home: const StatsPage(),
    overrides: stats.overrides,
    opener: (context, openerRef) {
      ref = openerRef;
      return SwitchOpener(context, ref);
    },
    steps: [
      ScenarioStep(label: label, action: 'open'),
      for (final (:label, :action, :press) in then)
        ScenarioStep(
          label: label,
          action: action,
          run: () async => press(ref.read(statsCommandsProvider)),
        ),
    ],
  );
}

ScenarioScreen _periods() => _screen(
  ScenarioStats(),
  label: 'This month',
  then: [
    (
      label: 'Today',
      action: 'press Day',
      press: (commands) => commands.setFrame(.day),
    ),
    (
      label: 'Another day',
      action: 'go back two days',
      press: (commands) => commands
        ..pressPrevious()
        ..pressPrevious(),
    ),
    (
      label: 'Last week',
      action: 'press Week and go back',
      press: (commands) => commands
        ..setFrame(.week)
        ..pressPrevious(),
    ),
    (
      label: 'Last year',
      action: 'press Year and go back',
      press: (commands) => commands
        ..setFrame(.year)
        ..pressPrevious(),
    ),
    (
      label: 'All time',
      action: 'press All time',
      press: (commands) => commands.setFrame(.allTime),
    ),
  ],
);

ScenarioScreen _none() =>
    _screen(ScenarioStats(hasListens: false), label: 'No listens yet');

ScenarioScreen _failed() {
  final stats = ScenarioStats(fails: true);
  return _screen(
    stats,
    label: 'Failed',
    then: [
      (
        label: 'Read again',
        action: 'try again',
        press: (commands) {
          stats.fails = false;
          commands.retry();
        },
      ),
    ],
  );
}

ScenarioScreen _sync() {
  final stats = ScenarioStats();
  return _screen(
    stats,
    label: 'This month',
    then: [
      (
        label: 'Syncing',
        action: 'refresh',
        press: (commands) {
          unawaited(commands.pressRefresh());
          stats.sync.line = const SyncingLine();
        },
      ),
      (
        label: 'Sync failed',
        action: 'get no answer',
        press: (_) {
          stats.sync.failCheck();
          stats.sync.line = const SyncFailedLine();
        },
      ),
      (
        label: 'Synced',
        action: 'have a later sync end well',
        press: (_) => stats.sync.line = const NoSyncLine(),
      ),
    ],
  );
}

ScenarioScreen _offline() => _screen(
  ScenarioStats(isOffline: true, pendingListens: 2),
  label: 'Offline',
);

ScenarioScreen _picker() => _screen(
  ScenarioStats(),
  label: 'This month',
  then: [
    (
      label: 'The months',
      action: 'press the period',
      press: (commands) => commands.pressPeriod(),
    ),
    (
      label: 'The year before',
      action: 'turn the picker back',
      press: (commands) => commands.pressPickerPrevious(),
    ),
    (
      label: 'A month picked',
      action: 'pick September 2025',
      press: (commands) => commands.pickPeriod(DateTime.utc(2025, 9)),
    ),
    (
      label: 'The week',
      action: 'press Week',
      press: (commands) => commands.setFrame(.week),
    ),
    (
      label: 'The days',
      action: 'press the period',
      press: (commands) => commands.pressPeriod(),
    ),
    (
      label: 'The year',
      action: 'close and press Year',
      press: (commands) => commands
        ..closePicker()
        ..setFrame(.year),
    ),
    (
      label: 'The years',
      action: 'press the period',
      press: (commands) => commands.pressPeriod(),
    ),
    (
      label: 'Closed',
      action: 'press Close',
      press: (commands) => commands.closePicker(),
    ),
  ],
);

typedef _RankingPress = void Function(RankingCommands commands);

/// The ranking of [kind] in November 2026 over [stats], first as it opens, and
/// then after each of [then].
ScenarioScreen _rankingScreen(
  ScenarioStats stats, {
  required String label,
  ItemKind kind = ItemKind.track,
  List<({String label, String action, _RankingPress press})> then = const [],
}) {
  final page = OpenRanking(kind, LocalMonthRange(2026, 11));
  late WidgetRef ref;
  return ScenarioScreen(
    home: RankingPage(page),
    overrides: stats.rankingOverrides,
    opener: (context, openerRef) {
      ref = openerRef;
      return SwitchOpener(context, ref);
    },
    steps: [
      ScenarioStep(label: label, action: 'open'),
      for (final (:label, :action, :press) in then)
        ScenarioStep(
          label: label,
          action: action,
          run: () async => press(ref.read(rankingCommandsProvider(page))),
        ),
    ],
  );
}

ScenarioScreen _rankedTracks() => _rankingScreen(
  ScenarioStats(),
  label: 'November',
  then: [
    (
      label: 'All rows',
      action: 'reach the end',
      press: (commands) => commands.loadMore(),
    ),
    (
      label: 'October',
      action: 'go back a month',
      press: (commands) => commands.pressPrevious(),
    ),
    (
      label: 'All time',
      action: 'press All time',
      press: (commands) => commands.setFrame(.allTime),
    ),
  ],
);

ScenarioScreen _rankedArtists() => _rankingScreen(
  ScenarioStats(),
  kind: .artist,
  label: 'Top artists',
  then: [
    (
      label: 'Playing',
      action: 'press Play',
      press: (commands) => commands.pressPlay(),
    ),
  ],
);

ScenarioScreen _rankedAlbums() => _rankingScreen(
  ScenarioStats(),
  kind: .album,
  label: 'Top albums',
  then: [
    (
      label: 'Shuffled',
      action: 'press Shuffle',
      press: (commands) => commands.pressShuffle(),
    ),
  ],
);

ScenarioScreen _rankingFailed() {
  final stats = ScenarioStats(fails: true);
  return _rankingScreen(
    stats,
    label: 'Failed',
    then: [
      (
        label: 'Read again',
        action: 'try again',
        press: (commands) {
          stats.fails = false;
          commands.retry();
        },
      ),
    ],
  );
}

ScenarioScreen _rankingMoreFailed() {
  final stats = ScenarioStats(failsMore: true);
  return _rankingScreen(
    stats,
    label: 'November',
    then: [
      (
        label: 'Later rows failed',
        action: 'reach the end',
        press: (commands) => commands.loadMore(),
      ),
      (
        label: 'All rows',
        action: 'try again',
        press: (commands) {
          stats.failsMore = false;
          commands.retry();
        },
      ),
    ],
  );
}

ScenarioScreen _rankingNone() =>
    _rankingScreen(ScenarioStats(hasListens: false), label: 'No listens');

// No album of the samples is downloaded, but some tracks are.
ScenarioScreen _rankingOffline() => _rankingScreen(
  ScenarioStats(isOffline: true),
  kind: .album,
  label: 'Offline',
);
