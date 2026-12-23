import 'package:flutter/widgets.dart';

import 'tokens.dart';

/// The time from one start of a scrolling line to the next: it rests 3 s, then
/// glides left by its [textWidth] and a gap of 56 px, at 22 px/s and with half
/// a second to get up to speed and half a second to stop.
///
/// The gap and the speed are those of [pace] 1, the body step, and grow with
/// it.
Duration marqueeCycle({required double textWidth, double pace = 1}) =>
    throw UnimplementedError();

/// How far left of its start a line [textWidth] wide stands at [time], in
/// pixels, from 0 to [textWidth] and the gap, where its start has come round
/// again.
///
/// [cycle] is the longest [marqueeCycle] of the lines shown together: a line
/// that has come round sooner waits there for the end of it. Null for a line
/// alone.
double marqueeShift(
  Duration time, {
  required double textWidth,
  double pace = 1,
  Duration? cycle,
}) => throw UnimplementedError();

/// One line of a [Marquee].
@immutable
class MarqueeLine {
  const MarqueeLine(this.text, {this.step = .body, this.style});

  final String text;

  /// The size, and with it the pace: a line in a step larger than body scrolls
  /// faster by as much, one in a smaller step as fast as body, whatever the
  /// reader's text scale is. The letters are drawn at the horizontal scale of
  /// the step.
  final OsmlType step;

  /// A colour or a weight over that of [step]. Without a colour the line has
  /// that of the [DefaultTextStyle].
  final TextStyle? style;
}

/// Lines of text, one under the other, that scroll when they are too long.
///
/// It is as wide as its longest line, at most as wide as the room it is given,
/// and as high as the lines. A line that fits stands still. One that does not
/// scrolls on the timeline of the line that takes longest; it is cut hard at
/// the box, with a column of ':' beside it wherever text runs on, whose middle
/// stands 4 px outside the box. The columns are not clipped and take no room.
///
/// Where [OsmlMotion] does not allow motion a line too long is cut with '…'.
///
/// A new text starts from its rest; any other rebuild changes nothing in the
/// timeline. A screen reader reads each whole text once.
class Marquee extends StatelessWidget {
  const Marquee({super.key, required this.lines, this.spacing = 0});

  final List<MarqueeLine> lines;

  /// The distance between two lines, in pixels.
  final double spacing;

  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}
