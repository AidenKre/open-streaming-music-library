import 'package:flutter/widgets.dart';
import 'package:frontend/features/stats/stats_viewmodel.dart';
import 'package:frontend/features/stats/view/chart_columns.dart';
import 'package:frontend/features/stats/view/chart_rows.dart';
import 'package:frontend/features/stats/view/chart_text.dart';
import 'package:frontend/features/stats/view/stats_calendar.dart';
import 'package:frontend/features/stats/view/stats_measures.dart';
import 'package:frontend/ui/design/pulled_up.dart';
import 'package:frontend/ui/design/section.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

/// The chart under its title.
///
/// The days of a month stand as a calendar. Other bars are columns. On compact
/// more than seven are rows, and so are those whose numbers would run into each
/// other above columns.
class StatsChartSection extends StatelessWidget {
  const StatsChartSection(this.chart, {super.key, required this.measures});

  final StatsChart chart;
  final StatsMeasures measures;

  static const _mostColumnsOnCompact = 7;
  static const _betweenNumbers = 4.0;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: .stretch,
    children: [
      PulledUp(by: measures.raisedChart, child: Section(chart.title)),
      if (chart.calendar case final calendar?)
        StatsCalendarDays(chart, calendar, measures: measures)
      else
        _bars,
    ],
  );

  Widget get _bars => OsmlTextScaleCap(
    child: LayoutBuilder(
      builder: (context, constraints) {
        final columns = ChartColumns(chart, measures: measures);
        return _hasRoomFor(columns, context, constraints.maxWidth)
            ? columns
            : ChartRows(chart);
      },
    ),
  );

  bool _hasRoomFor(ChartColumns columns, BuildContext context, double width) {
    if (measures == .compact && chart.bars.length > _mostColumnsOnCompact) {
      return false;
    }
    final widest = ChartText.widestAt(context, [
      for (final bar in chart.bars) ?bar.number,
    ]);
    return widest + _betweenNumbers <= columns.slotWidthAt(context, width);
  }
}
