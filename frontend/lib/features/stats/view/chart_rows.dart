import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:frontend/features/stats/stats_viewmodel.dart';
import 'package:frontend/features/stats/view/chart_bar.dart';
import 'package:frontend/features/stats/view/chart_text.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/rule.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

/// The chart as rows, one for each listed time: its name, the bar, and the
/// number in a column at the right. The scale stands below the last one.
///
/// A time that has not begun has a row without a number.
class ChartRows extends StatelessWidget {
  const ChartRows(this.chart, {super.key});

  final StatsChart chart;

  static const _nameWidth = 48.0;
  static const _numberWidth = 54.0;
  static const _rowHeight = 30.0;
  static const _below = 6.0;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final scale = textScaleOf(context);
      final inset = context.osml.space(.xxs);
      final width = constraints.maxWidth - 2 * inset;
      final places = (
        name: _nameWidth * scale,
        bar: math.max(0.0, width - (_nameWidth + _numberWidth) * scale),
        rowHeight: _rowHeight * math.max(1.0, scale),
      );
      final listed = [
        for (final (index, bar) in chart.bars.indexed)
          if (bar.isListed) (seed: index + 3, bar: bar),
      ];
      return Padding(
        padding: EdgeInsets.fromLTRB(
          inset,
          context.osml.space(.sm),
          inset,
          _below,
        ),
        child: Column(
          crossAxisAlignment: .stretch,
          children: [
            for (final (:seed, :bar) in listed)
              SpokenBar(
                bar,
                child: _Row(bar, seed: seed, places: places),
              ),
            if (chart.scale.isNotEmpty) _Scale(chart.scale, places: places),
          ],
        ),
      );
    },
  );
}

/// How wide the names and the longest bar are, and how high a row is.
typedef _Places = ({double name, double bar, double rowHeight});

class _Row extends StatelessWidget {
  const _Row(this.bar, {required this.seed, required this.places});

  final StatsBar bar;
  final int seed;
  final _Places places;

  static const _barHeight = 18.0;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: places.rowHeight,
    child: Padding(
      padding: EdgeInsets.only(bottom: context.osml.space(.xs)),
      child: Row(
        children: [
          SizedBox(width: places.name, child: ChartText(bar.label)),
          SizedBox(
            width: bar.share == 0 ? 2 : math.max(3, bar.share * places.bar),
            height: _barHeight,
            child: ChartBar(
              isEmpty: bar.share == 0,
              slip: const Offset(3, 3),
              seed: seed,
            ),
          ),
          if (bar.number case final number?)
            Expanded(
              child: Align(
                alignment: .centerRight,
                child: ChartText(number, isStrong: true),
              ),
            ),
        ],
      ),
    ),
  );
}

/// The line below the rows, with each number of the scale under its place.
class _Scale extends StatelessWidget {
  const _Scale(this.numbers, {required this.places});

  final List<String> numbers;
  final _Places places;

  static const _numberRoom = 80.0;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: SizedBox(
      height: 28 * textScaleOf(context),
      child: Stack(
        clipBehavior: .none,
        children: [
          Positioned(
            left: places.name,
            width: places.bar,
            top: 0,
            child: const Rule(color: .borderStrong, seed: 5),
          ),
          for (final (index, number) in numbers.indexed)
            Positioned(
              left:
                  places.name +
                  places.bar * index / (numbers.length - 1) -
                  _numberRoom / 2,
              width: _numberRoom,
              top: 8,
              child: Center(heightFactor: 1, child: ChartText(number)),
            ),
        ],
      ),
    ),
  );
}
