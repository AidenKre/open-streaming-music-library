import 'package:flutter/widgets.dart';

/// A sliver with the box [column], [columnWidth] wide, at its left and [sliver]
/// in the rest of the width. It is as long as the longer of the two.
///
/// The [column] scrolls up to the top of the window and stays there until the
/// end of this sliver. Where it is higher than the window, less the bottom
/// padding of [MediaQuery], it scrolls with the rest, so that all of it can be
/// reached.
class BesideStayingColumn extends StatelessWidget {
  const BesideStayingColumn({
    super.key,
    required this.columnWidth,
    required this.column,
    required this.sliver,
  });

  final double columnWidth;
  final Widget column;
  final Widget sliver;

  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}
