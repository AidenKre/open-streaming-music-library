import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:frontend/features/stats/stats_viewmodel.dart';
import 'package:frontend/features/stats/view/chart_bar.dart';
import 'package:frontend/features/stats/view/chart_text.dart';
import 'package:frontend/features/stats/view/stats_measures.dart';
import 'package:frontend/ui/design/rule.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

/// The chart as columns: the number above each one, its time below, and the
/// scale at the left with a faint line for its middle and its end.
///
/// A time without a listen is a thin line without a number. Where the names of
/// the times do not fit beside each other, only every third, sixth or twelfth
/// one is there.
class ChartColumns extends StatelessWidget {
  const ChartColumns(this.chart, {super.key, required this.measures});

  final StatsChart chart;
  final StatsMeasures measures;

  /// The room above the scale, for the number of the highest column.
  static const _headroom = 22.0;

  /// The room between the columns and the names of the times.
  static const _aboveNames = 10.0;
  static const _nameHeight = 18.0;

  static const _besideScale = 8.0;
  static const _betweenNames = 8.0;

  /// How wide the place of one column is, with the room beside it, where the
  /// chart is [width] wide.
  double slotWidthAt(BuildContext context, double width) =>
      (width - _plotLeftAt(context) - measures.plotRight) / chart.bars.length;

  double _plotLeftAt(BuildContext context) => math.max(
    measures.plotLeft,
    ChartText.widestAt(context, chart.scale) +
        _besideScale -
        measures.scaleReach,
  );

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final scale = textScaleOf(context);
      final left = _plotLeftAt(context);
      final slot = slotWidthAt(context, constraints.maxWidth);
      final base = measures.abovePlot + _headroom * scale + measures.plotHeight;
      final step = _nameStepAt(context, slot);
      return SizedBox(
        height:
            base + _aboveNames + _nameHeight * scale + measures.belowColumns,
        child: Stack(
          clipBehavior: .none,
          children: [
            ..._scaleAt(base, left: left),
            _line(base + 2, left: left, isBase: true),
            for (final (index, bar) in chart.bars.indexed)
              Positioned(
                left: left + index * slot,
                width: slot,
                top: 0,
                bottom: 0,
                child: SpokenBar(
                  bar,
                  child: _Column(
                    bar,
                    seed: index + 3,
                    height: math.max(3, bar.share * measures.plotHeight),
                    base: base,
                    besideBar: chart.bars.length > 20 ? 2.5 : 8,
                    isNamed: index % step == 0,
                  ),
                ),
              ),
          ],
        ),
      );
    },
  );

  /// Of how many times in a row only the first is named.
  int _nameStepAt(BuildContext context, double slot) {
    final widest = ChartText.widestAt(context, [
      for (final bar in chart.bars) bar.label,
    ]);
    return const [1, 3, 6].firstWhere(
      (step) => widest + _betweenNames <= step * slot,
      orElse: () => 12,
    );
  }

  /// The numbers of the scale with their lines.
  Iterable<Widget> _scaleAt(double base, {required double left}) sync* {
    final numbers = chart.scale;
    for (final (index, number) in numbers.indexed) {
      final y = base - measures.plotHeight * index / (numbers.length - 1);
      if (index > 0) yield _line(y, left: left, isBase: false);
      yield Positioned(
        left: -measures.scaleReach,
        width: left + measures.scaleReach - _besideScale,
        top: y - _nameHeight,
        height: 2 * _nameHeight,
        child: ExcludeSemantics(
          child: Align(alignment: .centerRight, child: ChartText(number)),
        ),
      );
    }
  }

  /// A typed line with its middle at [y].
  Widget _line(double y, {required double left, required bool isBase}) =>
      Positioned(
        left: left,
        right: measures.plotRight,
        top: y - 6,
        child: Rule(
          color: isBase ? .borderStrong : .border,
          seed: isBase ? 5 : 6,
        ),
      );
}

/// One column in its place, with its number and its name.
class _Column extends StatelessWidget {
  const _Column(
    this.bar, {
    required this.seed,
    required this.height,
    required this.base,
    required this.besideBar,
    required this.isNamed,
  });

  final StatsBar bar;
  final int seed;

  /// How high it is with a listen.
  final double height;

  /// Where it ends, from the top.
  final double base;

  final double besideBar;
  final bool isNamed;

  /// How far a number stands above its column.
  static const _aboveBar = 4.0;

  @override
  Widget build(BuildContext context) {
    final isEmpty = bar.share == 0;
    final top = base - (isEmpty ? 2 : height);
    return LayoutBuilder(
      builder: (_, constraints) => Stack(
        clipBehavior: .none,
        children: [
          Positioned(
            left: besideBar,
            right: besideBar,
            top: top,
            height: base - top,
            child: ChartBar(
              isEmpty: isEmpty,
              slip: const Offset(4, 3),
              seed: seed,
            ),
          ),
          if (bar.number case final number? when !isEmpty)
            Positioned(
              left: 0,
              right: 0,
              bottom: constraints.maxHeight - top + _aboveBar,
              child: Center(heightFactor: 1, child: ChartText(number)),
            ),
          if (isNamed)
            Positioned(
              // A name may be wider than its column.
              left: -constraints.maxWidth * 3,
              right: -constraints.maxWidth * 3,
              top: base + ChartColumns._aboveNames,
              child: Center(heightFactor: 1, child: ChartText(bar.label)),
            ),
        ],
      ),
    );
  }
}
