import 'dart:math' as math;

import 'package:frontend/models/app/value_equal.dart';

/// The unit of the numbers of a bar chart.
enum ChartUnit {
  minutes(60, decimals: 0, label: 'Minutes'),
  hours(3600, decimals: 1, label: 'Hours'),
  days(86400, decimals: 1, label: 'Days');

  const ChartUnit(this.seconds, {required this.decimals, required this.label});
  final int seconds;
  final String label;

  /// How many decimals its numbers have at most.
  final int decimals;
}

/// The scale of a bar chart of listening times, from 0 to [top]. The whole
/// chart has one [unit], the first in which every bar is under 100; only in the
/// last unit can a bar be longer.
final class ChartScale extends ValueEqual {
  const ChartScale._(this.unit, this.top);

  /// The scale of a chart with a bar for each of [seconds]; null when none has
  /// any listening.
  static ChartScale? of(Iterable<double> seconds) {
    final largest = seconds.fold(0.0, math.max);
    if (largest <= 0) return null;
    final unit = ChartUnit.values.firstWhere(
      (unit) => largest < 100 * unit.seconds,
      orElse: () => ChartUnit.values.last,
    );
    return ChartScale._(unit, _roundedTop(largest / unit.seconds, unit));
  }

  static double _roundedTop(double largest, ChartUnit unit) {
    if (unit.decimals == 0 && largest <= 10) {
      // Even tops only: without decimals, half of 3 would read 2.
      return const [2.0, 4.0, 6.0, 8.0, 10.0].firstWhere((t) => t >= largest);
    }
    var magnitude = 1.0;
    while (largest > 10 * magnitude) {
      magnitude *= 10;
    }
    const steps = [1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 8.0, 10.0];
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

  /// Rounded, but what is under 100 never reads as 100. A whole number has no
  /// decimals.
  String _text(double value) {
    final underLimit = 100 - 1 / math.pow(10, unit.decimals);
    final shown = value < 100 ? math.min(value, underLimit) : value;
    final text = shown.toStringAsFixed(unit.decimals);
    return text.endsWith('.0') ? text.substring(0, text.length - 2) : text;
  }

  @override
  List<Object?> get fields => [unit, top];
}
