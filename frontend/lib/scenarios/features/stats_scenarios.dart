import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/stats/stats.dart';
import 'package:frontend/features/stats/stats_viewmodel.dart';
import 'package:frontend/models/app/sync_line.dart';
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
List<Scenario> statsScenarios() => const [
  Scenario(name: 'stats_periods', open: _periods),
  Scenario(name: 'stats_none', open: _none),
  Scenario(name: 'stats_failed', open: _failed),
  Scenario(name: 'stats_sync', open: _sync),
  Scenario(name: 'stats_offline', open: _offline),
  Scenario(name: 'stats_picker', open: _picker),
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
