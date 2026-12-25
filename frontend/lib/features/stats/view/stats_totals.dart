import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:frontend/features/stats/stats_viewmodel.dart';
import 'package:frontend/features/stats/view/stats_measures.dart';
import 'package:frontend/ui/design/lettering.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/spaced_capitals.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

/// The totals, each value under its label: four in a line, or two on compact.
class StatsTotals extends StatelessWidget {
  const StatsTotals(this.totals, {super.key, required this.measures});

  final List<StatsTotal> totals;
  final StatsMeasures measures;

  @override
  Widget build(BuildContext context) => OsmlTextScaleCap(
    child: Padding(
      padding: EdgeInsets.only(top: measures.aboveTotals),
      child: Column(
        crossAxisAlignment: .stretch,
        spacing: context.osml.space(.xs),
        children: [
          for (
            var first = 0;
            first < totals.length;
            first += measures.totalsPerLine
          )
            Row(
              crossAxisAlignment: .start,
              children: [
                for (
                  var index = first;
                  index <
                      math.min(first + measures.totalsPerLine, totals.length);
                  index++
                )
                  Expanded(
                    // On compact the first column is a little wider.
                    flex: measures == .compact && index.isEven ? 190 : 164,
                    child: _Total(totals[index]),
                  ),
              ],
            ),
        ],
      ),
    ),
  );
}

class _Total extends StatelessWidget {
  const _Total(this.total);

  final StatsTotal total;

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    label: total.label,
    value: total.value,
    excludeSemantics: true,
    child: Column(
      crossAxisAlignment: .start,
      spacing: 9,
      children: [
        Padding(
          padding: EdgeInsets.only(left: context.osml.space(.xxs)),
          child: SpacedCapitals(total.label, ink: .secondInk),
        ),
        // Unlike a title it is not in capitals: '6 h 23 m'.
        Lettering(
          total.value,
          step: .displayCompact,
          ink: context.osml.color(.text),
          print: .twice,
        ),
      ],
    ),
  );
}
