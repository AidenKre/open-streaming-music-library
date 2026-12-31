import 'package:frontend/ui/design/layout.dart';

/// Where the parts of the page stand.
enum StatsMeasures {
  compact(
    left: 14,
    right: 14,
    aboveFrames: 6,
    periodWidth: 136,
    periodGap: 6,
    jumpSides: -16,
    aboveTotals: 24,
    totalsInset: 4,
    totalsPerLine: 2,
    raisedChart: 4,
    chartInset: 2,
    plotHeight: 62,
    abovePlot: 14,
    scaleReach: 10,
    plotLeft: 30,
    plotRight: 2,
    belowColumns: -10,
    dayPitch: 46,
    dayNumberTop: 19,
  ),
  wide._wide(right: 64),

  /// For a page beside the docked queue, and one in a narrower window.
  narrowWide._wide(right: 50);

  const StatsMeasures({
    required this.left,
    required this.right,
    required this.aboveFrames,
    required this.periodWidth,
    required this.periodGap,
    required this.jumpSides,
    required this.aboveTotals,
    required this.totalsInset,
    required this.totalsPerLine,
    required this.raisedChart,
    required this.chartInset,
    required this.plotHeight,
    required this.abovePlot,
    required this.scaleReach,
    required this.plotLeft,
    required this.plotRight,
    required this.belowColumns,
    required this.dayPitch,
    required this.dayNumberTop,
  });

  const StatsMeasures._wide({required this.right})
    : left = 48,
      aboveFrames = 58,
      periodWidth = 230,
      periodGap = 8,
      jumpSides = 4,
      aboveTotals = 20,
      totalsInset = 0,
      totalsPerLine = 4,
      raisedChart = 6,
      chartInset = 0,
      plotHeight = 78,
      abovePlot = 12,
      scaleReach = 0,
      plotLeft = 48,
      plotRight = 16,
      belowColumns = 6,
      dayPitch = 52,
      dayNumberTop = 22;

  /// Those for a page [width] pixels wide in [layout].
  factory StatsMeasures.of(OsmlLayout layout, {required double width}) =>
      layout.responsive(
        compact: compact,
        wide: width >= _leastWide ? wide : narrowWide,
      );

  static const _leastWide = 1180.0;

  /// The margins of the page.
  final double left;
  final double right;

  /// The least room between the header and the frames.
  final double aboveFrames;

  /// The least width of the button that names the period.
  final double periodWidth;

  /// The room between the buttons of the period.
  final double periodGap;

  /// How much wider the button back to the current period is than one usually
  /// is with its label.
  final double jumpSides;

  final double aboveTotals;

  /// The room at the sides of the totals and of the chart, besides the margins.
  final double totalsInset;
  final double chartInset;

  final int totalsPerLine;

  /// How far the heading of the chart is raised into the last totals.
  final double raisedChart;

  /// How high the longest column can be, up to the end of the scale.
  final double plotHeight;

  /// The room between the heading and the numbers of the columns.
  final double abovePlot;

  /// How far the numbers of the scale may reach into the margin of the page.
  final double scaleReach;

  /// The least room beside the columns, at the left for the scale.
  final double plotLeft;
  final double plotRight;

  /// The room below a chart of columns, under the names of its times; less than
  /// none where the next heading reaches up to them.
  final double belowColumns;

  /// From one row of a calendar to the next, and where the number of a day
  /// stands in its cell.
  final double dayPitch;
  final double dayNumberTop;
}
