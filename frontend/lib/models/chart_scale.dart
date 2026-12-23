import 'dart:math' as math;

import 'package:frontend/models/app/value_equal.dart';

/// The unit of the numbers of a bar chart.
enum ChartUnit {
  minutes(60),
  hours(3600),
  days(86400);

  const ChartUnit(this.seconds);
  final int seconds;
}

/// The scale of a bar chart of listening times, from 0 to [top]. The whole
/// chart has one [unit], so its numbers stay under 100: only days, the largest
/// unit, go above.
final class ChartScale extends ValueEqual {
  const ChartScale._(this.unit, this.top);

  /// The scale of a chart with a bar for each of [seconds]; null when none has
  /// any listening.
  static ChartScale? of(Iterable<double> seconds) {
    final largest = seconds.fold(0.0, math.max);
    if (largest <= 0) return null;
    final unit = ChartUnit.values.firstWhere(
      (unit) => largest < 100 * unit.seconds,
      orElse: () => ChartUnit.days,
    );
    return ChartScale._(unit, _roundedTop(largest / unit.seconds, unit));
  }

  static double _roundedTop(double largest, ChartUnit unit) {
    if (unit == ChartUnit.minutes && largest <= 10) {
      // Whole minutes: half of an odd top would read as another number.
      return const [2.0, 4.0, 6.0, 8.0, 10.0].firstWhere((t) => t >= largest);
    }
    var magnitude = 1.0;
    while (largest > 10 * magnitude) {
      magnitude *= 10;
    }
    const steps = [1.0, 2.0, 2.5, 3.0, 4.0, 5.0, 6.0, 8.0, 10.0];
    return magnitude * steps.firstWhere((s) => s * magnitude >= largest);
  }

  final ChartUnit unit;

  /// The rounded end of the scale, in [unit].
  final double top;

  /// The numbers along the scale: 0, half and [top].
  List<String> get labels => ['0', _text(top / 2), _text(top)];

  /// The number at the bar of [seconds].
  String numberOf(double seconds) => _text(seconds / unit.seconds);

  /// How much of the scale the bar of [seconds] fills, from 0 to 1.
  double shareOf(double seconds) => seconds / unit.seconds / top;

  /// Rounded, but what is under 100 never reads as 100.
  String _text(double value) {
    final (decimals, underLimit) = unit == ChartUnit.minutes
        ? (0, 99.0)
        : (1, 99.9);
    final shown = value < 100 ? math.min(value, underLimit) : value;
    return shown.toStringAsFixed(decimals);
  }

  @override
  List<Object?> get fields => [unit, top];
}
