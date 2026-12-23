import 'package:flutter/widgets.dart';

/// Water that now and then drips from the two ends of the upper edge of a bar
/// and runs down its front. It is laid over the bar, in the same box.
///
/// It draws only on a strip of 36 pixels at each end, only while a drip runs
/// there, and takes no press. Like a `RainLayer` it stops where [TickerMode] is
/// off and while the app is in the background.
class RainDrips extends StatefulWidget {
  const RainDrips({
    super.key,
    required this.isFalling,
    required this.firstInk,
    required this.secondInk,
  });

  /// Without rain nothing drips.
  final bool isFalling;

  final Color firstInk;
  final Color secondInk;

  @override
  State<RainDrips> createState() => _RainDripsState();
}

class _RainDripsState extends State<RainDrips> {
  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}
