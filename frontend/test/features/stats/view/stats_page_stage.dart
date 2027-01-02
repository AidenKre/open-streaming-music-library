import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/stats/stats.dart';
import 'package:frontend/features/stats/stats_viewmodel.dart';
import 'package:frontend/features/stats/view/chart_bar.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/stats_period.dart';
import 'package:frontend/ui/design/page_frame_scope.dart';

import '../../../helpers/osml_app.dart';
import '../../../helpers/pump_app.dart';
import '../../../helpers/sample_bell.dart';
import '../../../ui/design/page_stage.dart' show compactWindow;
import '../../../ui/design/print_piece.dart' show linesOf, targetsOf;
import '../fake_stats_commands.dart';

export '../../../ui/design/page_stage.dart' show compactWindow, wideWindow;

const novemberPeriod = StatsPeriod(
  title: 'November 2026',
  shortTitle: 'Nov 2026',
  canGoNext: true,
  canGoToCurrent: true,
);

const sampleTotals = [
  StatsTotal('Listening time', '8 h 49 m'),
  StatsTotal('Plays', '150'),
  StatsTotal('Unique tracks', '84'),
  StatsTotal('Active days', '30'),
];

/// A bar that is in every form of a chart.
StatsBar statsBar(String label, String? number, double share) =>
    StatsBar(label: label, number: number, share: share, isListed: true);

StatsChart chartOf(
  List<StatsBar> bars, {
  String title = 'Minutes per day',
  List<String> scale = const ['0', '50', '100'],
}) => StatsChart(title: title, scale: scale, bars: bars, calendar: null);

/// Two days with listens and one without.
final threeDays = chartOf([
  statsBar('Mon', '64', 0.64),
  statsBar('Tue', '0', 0),
  statsBar('Wed', '32', 0.32),
]);

StatsNumbers numbersOf(
  StatsChart chart, {
  String? since,
  List<StatsTotal> totals = sampleTotals,
  List<StatsTopList> topLists = const [],
}) => StatsNumbers(
  since: since,
  totals: totals,
  chart: chart,
  topLists: topLists,
);

/// A row of a top list, which can be tapped unless told otherwise. Its id is
/// its name.
StatsRow statsRow(
  int rank,
  String name, {
  String time = '1 h',
  String? plays = '3 plays',
  bool isGone = false,
  bool canTap = true,
}) => StatsRow(
  id: name,
  rank: rank,
  name: name,
  time: time,
  plays: plays,
  isGone: isGone,
  canTap: canTap,
);

/// The three top lists, each with the rows of its names.
List<StatsTopList> topListsOf({
  required List<StatsRow> artists,
  required List<StatsRow> albums,
  required List<StatsRow> tracks,
}) => [
  StatsTopList(kind: .artist, title: 'Top artists', rows: artists),
  StatsTopList(kind: .album, title: 'Top albums', rows: albums),
  StatsTopList(kind: .track, title: 'Top tracks', rows: tracks),
];

/// Shows November 2026 unless told otherwise.
StatsState statsState({
  LoadStatus status = const ReadyStatus(),
  SyncLine syncLine = const NoSyncLine(),
  String? note,
  StatsFrame frame = StatsFrame.week,
  StatsPeriod? period = novemberPeriod,
  StatsNumbers? numbers,
  StatsPicker? picker,
  bool isOffline = false,
}) => StatsState(
  status: status,
  syncLine: syncLine,
  note: note,
  frame: frame,
  period: period,
  numbers: status is LoadingStatus || status is ErrorStatus
      ? null
      : numbers ?? numbersOf(threeDays),
  picker: picker,
  isOffline: isOffline,
  isBusy: false,
);

/// Gives the page [state] and has its commands recorded in [commands].
List<Override> statsFakes(StatsState state, {StatsCommands? commands}) => [
  statsStateProvider.overrideWithBuild((_, _) => state),
  statsCommandsProvider.overrideWithValue(commands ?? FakeStatsCommands()),
];

/// Shows the page in [state], and returns what records its commands.
Future<FakeStatsCommands> showStats(
  WidgetTester tester,
  StatsState state, {
  Size window = compactWindow,
}) async {
  final commands = FakeStatsCommands();
  await showOnStatsStage(
    tester,
    const StatsPage(),
    window: window,
    overrides: statsFakes(state, commands: commands),
  );
  return commands;
}

/// Shows [child] as large as [window], in the place of the page.
Future<void> showOnStatsStage(
  WidgetTester tester,
  Widget child, {
  required Size window,
  List<Override> overrides = const [],
}) async {
  await pumpApp(
    tester,
    PageFrameScope(
      bell: window.width < 1000 ? const SampleBell(count: 3) : null,
      child: child,
    ),
    surface: window,
    overrides: overrides,
    wrap: (page, overrides) => ProviderScope(
      key: UniqueKey(),
      overrides: overrides,
      child: osmlApp(.dark, page),
    ),
  );
  await tester.pump();
}

final _page = find.byType(StatsPage);

/// Where the lines that read [text] stand, from the top.
List<Rect> linesReading(WidgetTester tester, String text) => [
  for (final line in linesOf(tester, _page))
    if (line.text == text) line.rect,
];

/// All lines of the page.
List<String> wordsOnPage(WidgetTester tester) => [
  for (final line in linesOf(tester, _page)) line.text,
];

/// Where all that is spoken as [name], with its kind, takes a press.
List<Rect> targetsNamed(WidgetTester tester, String name) => [
  for (final target in targetsOf(tester, _page))
    if (target.name == name) target.rect,
];

/// Presses what is spoken as [name], also when it is off.
Future<void> pressOnPage(WidgetTester tester, String name) async {
  await tester.tapAt(targetsNamed(tester, name).single.center);
  await tester.pump();
}

/// The bars of the chart, in the order of its times: where each stands, and
/// whether it is that of a time without a listen.
List<({Rect rect, bool isEmpty})> barsOnPage(WidgetTester tester) => [
  for (final element in find.byType(ChartBar).evaluate())
    (
      rect: tester.getRect(find.byWidget(element.widget)),
      isEmpty: (element.widget as ChartBar).isEmpty,
    ),
];
