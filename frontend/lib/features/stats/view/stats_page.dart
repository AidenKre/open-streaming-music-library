import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/stats/stats_viewmodel.dart';
import 'package:frontend/features/stats/view/stats_chart_section.dart';
import 'package:frontend/features/stats/view/stats_controls.dart';
import 'package:frontend/features/stats/view/stats_measures.dart';
import 'package:frontend/features/stats/view/stats_totals.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/ui/common/page_state.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/page_spec.dart';
import 'package:frontend/ui/design/page_template.dart';
import 'package:frontend/ui/design/refresh_button.dart';

/// The statistics page: how much was listened to in one period, as four totals
/// and a chart.
///
/// The frames and the buttons of the period stand above whatever the page
/// shows, so that another period can be chosen while one loads, has failed or
/// has no listens. The line of the sync and the note stand above them.
///
/// The days of a month, which stand as a calendar, the top lists and the picker
/// are not drawn.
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
              onRefresh: () async => commands.pressRefresh(),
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
      child: StatsControls(state, commands, measures: measures),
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
          if (numbers.chart.calendar == null)
            _inMargins(
              measures,
              inset: measures.chartInset,
              StatsChartSection(numbers.chart, measures: measures),
            ),
        ],
      ],
    ),
  ];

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
