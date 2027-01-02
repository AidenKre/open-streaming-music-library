import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/stats/stats_viewmodel.dart';
import 'package:frontend/features/stats/view/stats_chart_section.dart';
import 'package:frontend/features/stats/view/stats_controls.dart';
import 'package:frontend/features/stats/view/stats_measures.dart';
import 'package:frontend/features/stats/view/stats_picker_opener.dart';
import 'package:frontend/features/stats/view/stats_top_lists.dart';
import 'package:frontend/features/stats/view/stats_totals.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/ui/common/page_state.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/page_spec.dart';
import 'package:frontend/ui/design/page_template.dart';
import 'package:frontend/ui/design/pulled_up.dart';
import 'package:frontend/ui/design/refresh_button.dart';

/// The statistics page: how much was listened to in one period, as four totals,
/// a chart and the top lists.
///
/// The frames and the buttons of the period stand above whatever the page
/// shows, so that another period can be chosen while one loads, has failed or
/// has no listens. The line of the sync and the note stand above them.
///
/// Beside the calendar of a month the top lists stand one below the other on a
/// wide page. The picker opens over the page.
class StatsPage extends ConsumerWidget {
  const StatsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(statsStateProvider);
    final commands = ref.watch(statsCommandsProvider);
    return OsmlLayoutBuilder(
      builder: (_, layout) => LayoutBuilder(
        builder: (_, page) => PageTemplate(
          PageSpec(
            title: PageTitle(
              'Listening stats',
              lineBelow: layout.atLeast(.wide) ? null : state.title,
            ),
            exit: .back,
            refresh: RefreshButton(
              enabled: state.canRefresh,
              onRefresh: commands.pressRefresh,
            ),
            awaitsList: switch (state.status) {
              LoadingStatus() || ErrorStatus() => true,
              EmptyStatus() || ReadyStatus() => false,
            },
            body: _bodyOf(
              state,
              commands,
              StatsMeasures.of(layout, width: page.maxWidth),
            ),
          ),
        ),
      ),
    );
  }

  static List<Widget> _bodyOf(
    StatsState state,
    StatsCommands commands,
    StatsMeasures measures,
  ) => [
    SliverToBoxAdapter(
      child: StatsPickerOpener(
        state: statsStateProvider,
        commands: statsCommandsProvider,
        measures: measures,
        builder: (buttonsKey) => StatsControls(
          state,
          commands,
          measures: measures,
          buttonsKey: buttonsKey,
        ),
      ),
    ),
    PageState(
      status: state.status,
      loading: const LoadingLook(shape: .rows),
      // No state of the page has an action.
      onAction: (_) {},
      onTryAgain: commands.retry,
      slivers: [
        if (state.numbers case final numbers?) ...[
          _inMargins(
            measures,
            inset: measures.totalsInset,
            StatsTotals(numbers.totals, measures: measures),
          ),
          _inMargins(
            measures,
            inset: measures.chartInset,
            _chartAndLists(numbers, commands, measures),
          ),
        ],
      ],
    ),
  ];

  static Widget _chartAndLists(
    StatsNumbers numbers,
    StatsCommands commands,
    StatsMeasures measures,
  ) {
    final chart = StatsChartSection(numbers.chart, measures: measures);
    Widget listsIn(TopListsPlace place) =>
        StatsTopLists(numbers.topLists, commands, place: place);
    final isWide = measures != .compact;
    if (isWide && numbers.chart.calendar != null) {
      return LayoutBuilder(
        builder: (_, constraints) => Row(
          crossAxisAlignment: .start,
          children: [
            SizedBox(
              width: constraints.maxWidth * _calendarShare,
              child: chart,
            ),
            SizedBox(width: constraints.maxWidth * _gapShare),
            Expanded(
              // Level with the heading of the calendar.
              child: PulledUp(
                by: measures.raisedChart,
                child: listsIn(.beside),
              ),
            ),
          ],
        ),
      );
    }
    return Column(
      crossAxisAlignment: .stretch,
      children: [chart, listsIn(isWide ? .abreast : .below)],
    );
  }

  /// Of the width of a wide page, that of a calendar with the lists beside it,
  /// and the room between them.
  static const _calendarShare = 686 / 1168;
  static const _gapShare = 46 / 1168;

  static Widget _inMargins(
    StatsMeasures measures,
    Widget child, {
    required double inset,
  }) => SliverPadding(
    padding: EdgeInsets.only(
      left: measures.left + inset,
      right: measures.right + inset,
    ),
    sliver: SliverToBoxAdapter(child: child),
  );
}
