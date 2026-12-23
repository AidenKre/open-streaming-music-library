import 'package:flutter/widgets.dart';

/// A sheet of paper under [child] that lies over the page: torn along the top
/// and the bottom, cut along the sides, over a soft shadow that is weaker on a
/// light background.
///
/// A hatched print in the first ink shows 7 pixels past its right and its
/// bottom edge. What reaches past [child] takes no room.
class TornSheet extends StatelessWidget {
  const TornSheet({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}
