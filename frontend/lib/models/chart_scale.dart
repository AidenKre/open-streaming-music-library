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
  static ChartScale? of(Iterable<double> seconds) => throw UnimplementedError();

  final ChartUnit unit;

  /// The rounded end of the scale, in [unit].
  final double top;

  /// The numbers along the scale: 0, half and [top].
  List<String> get labels => throw UnimplementedError();

  /// The number at the bar of [seconds].
  String numberOf(double seconds) => throw UnimplementedError();

  /// How much of the scale the bar of [seconds] fills, from 0 to 1.
  double shareOf(double seconds) => throw UnimplementedError();

  @override
  List<Object?> get fields => [unit, top];
}
