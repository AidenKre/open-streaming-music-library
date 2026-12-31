import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:frontend/features/stats/stats_viewmodel.dart';
import 'package:frontend/features/stats/view/chart_text.dart';
import 'package:frontend/features/stats/view/stats_measures.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/rough_cut.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';
import 'package:frontend/ui/design/tokens.dart';

/// The days of a month as a calendar: each day's number in its cell, on a wash
/// that is the stronger the longer the day was. A day that has not begun has
/// only its date.
class StatsCalendarDays extends StatelessWidget {
  const StatsCalendarDays(
    this.chart,
    this.calendar, {
    super.key,
    required this.measures,
  });

  final StatsChart chart;
  final StatsCalendar calendar;
  final StatsMeasures measures;

  /// The room above the cells, for the weekdays.
  static const _weekdaysHeight = 24.0;
  static const _aboveWeekdays = 2.0;

  /// Half the room between two cells.
  static const _besideCell = 2.0;

  @override
  Widget build(BuildContext context) => OsmlTextScaleCap(
    child: LayoutBuilder(
      builder: (context, constraints) {
        final scale = math.max(1.0, textScaleOf(context));
        final columns = calendar.weekdays.length;
        final columnWidth = constraints.maxWidth / columns;
        final rowHeight = measures.dayPitch * scale;
        final top = _weekdaysHeight * scale;
        final rows = ((calendar.daysBefore + chart.bars.length) / columns)
            .ceil();
        final most = chart.bars.fold(
          0.0,
          (most, bar) => math.max(most, bar.share),
        );
        return Padding(
          padding: const EdgeInsets.only(top: _aboveWeekdays),
          child: SizedBox(
            height: top + rows * rowHeight,
            child: Stack(
              children: [
                for (final (column, weekday) in calendar.weekdays.indexed)
                  Positioned(
                    left: column * columnWidth,
                    width: columnWidth,
                    top: 0,
                    child: Center(heightFactor: 1, child: ChartText(weekday)),
                  ),
                for (final (index, bar) in chart.bars.indexed)
                  Positioned(
                    left:
                        (calendar.daysBefore + index) % columns * columnWidth +
                        _besideCell,
                    top:
                        top +
                        (calendar.daysBefore + index) ~/ columns * rowHeight,
                    width: columnWidth - 2 * _besideCell,
                    height: rowHeight - 2 * _besideCell,
                    child: SpokenBar(
                      bar,
                      child: _Day(
                        bar,
                        ofMost: most == 0 ? 0 : bar.share / most,
                        seed: index + 1,
                        measures: measures,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    ),
  );
}

class _Day extends StatelessWidget {
  const _Day(
    this.bar, {
    required this.ofMost,
    required this.seed,
    required this.measures,
  });

  final StatsBar bar;

  /// How long the day was, from 0 to 1 of the longest one.
  final double ofMost;
  final int seed;
  final StatsMeasures measures;

  static const _leastWash = 0.10;
  static const _washRange = 0.42;

  @override
  Widget build(BuildContext context) {
    final osml = context.osml;
    final date = osml
        .type(measures == .compact ? .label : .detail)
        .copyWith(color: osml.color(.textMuted), fontWeight: FontWeight.w400);
    return CustomPaint(
      painter: bar.number == null
          ? null
          : _WashPainter(
              osml
                  .color(.firstInk)
                  .withValues(alpha: _leastWash + _washRange * ofMost),
              seed: seed,
            ),
      child: Stack(
        children: [
          Positioned(left: 5, top: 3, child: Text(bar.label, style: date)),
          if (bar.number case final number?)
            Positioned(
              left: 2,
              right: 2,
              top: measures.dayNumberTop * textScaleOf(context),
              child: FittedBox(
                fit: .scaleDown,
                child: Text(
                  number,
                  style: osml
                      .type(.title)
                      .copyWith(
                        color: osml.color(.text),
                        fontWeight: OsmlWeight.label,
                      ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _WashPainter extends CustomPainter {
  const _WashPainter(this.ink, {required this.seed});

  final Color ink;
  final int seed;

  @override
  void paint(Canvas canvas, Size size) => canvas.drawPath(
    cutRoughly(Offset.zero & size, seed: seed, amplitude: 0.5),
    Paint()..color = ink,
  );

  @override
  bool shouldRepaint(_WashPainter old) => ink != old.ink || seed != old.seed;
}
