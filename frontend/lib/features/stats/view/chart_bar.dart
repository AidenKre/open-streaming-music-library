import 'package:flutter/widgets.dart';

/// One bar of a chart, as large as its box.
class ChartBar extends StatelessWidget {
  const ChartBar({
    super.key,
    required this.isEmpty,
    required this.slip,
    required this.seed,
  });

  final bool isEmpty;
  final Offset slip;
  final int seed;

  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}
