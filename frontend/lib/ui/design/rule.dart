import 'package:flutter/widgets.dart';

import 'tokens.dart';

/// A line typed from the left to the right edge of the room it is given, with
/// a mark missing here and there. It is 12 pixels high, the line in the middle.
class Rule extends StatelessWidget {
  const Rule({super.key, this.color = OsmlColor.border, this.seed = 0});

  final OsmlColor color;

  /// Picks the marks of the line and the missing ones, so that rules in a list
  /// are not broken alike.
  final int seed;

  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}
