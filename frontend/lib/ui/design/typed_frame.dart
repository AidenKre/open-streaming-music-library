import 'package:flutter/widgets.dart';

import 'ink_marks.dart';

// The measures here are from the approved drawing: see tokens.dart.

/// The marks the edges of a typed frame are picked from.
enum FrameMarks {
  /// Closed, for a field that has the focus, for a toast, and for the outer one
  /// of the two frames on a double lined sheet.
  closed(level: '=', upright: '|'),

  /// With wide gaps, for a field that waits to be typed in, and for the row
  /// that stands for more notices.
  broken(level: '- - - - -=- -', upright: ':'),

  /// [broken] without its heavier marks, for one of many fields in a form.
  brokenLightly(level: '- - - -', upright: ':'),

  /// Closed, of thinner marks than [closed], for the inner one of the two
  /// frames on a double lined sheet.
  closedThinly(level: '-', upright: ':'),

  /// Nearly closed, for a frame that shows no state.
  plain(level: '------=--~-', upright: '||||:|!|'),

  /// With about every second mark left out, for the place of a cover that loads
  /// or that there is none of.
  sparse(level: '- ', upright: ':'),

  /// Typed twice, the second time a pixel further right and down, for a choice
  /// of a list.
  twice(level: '=-', upright: '|', again: (level: '-=', upright: ':'));

  const FrameMarks({
    required String level,
    required String upright,
    _EdgeMarks? again,
  }) : _first = (level: level, upright: upright),
       _again = again;

  final _EdgeMarks _first;

  /// What is typed over the frame, null for nothing.
  final _EdgeMarks? _again;
}

typedef _EdgeMarks = ({String level, String upright});

/// How far the marks of a frame reach out of it, and into it.
const frameMarksReach = EdgeInsets.all(4);

/// Types [marks] along the four edges of [frame], half of each outside, and a
/// '+' on each corner.
///
/// [seed] picks the marks, so that frames below each other are not typed alike.
/// An [ink] that changes from frame to frame may only take a few values, for
/// the marks are laid out once in each and kept.
void paintFrame(
  Canvas canvas,
  Rect frame, {
  required FrameMarks marks,
  required Color ink,
  required int seed,
}) {
  _typeEdges(canvas, frame, marks._first, ink: ink, seed: seed);
  if (marks._again case final again?) {
    final below = frame.shift(const Offset(1, 1));
    _typeEdges(canvas, below, again, ink: ink, seed: seed + 4);
  }
}

void _typeEdges(
  Canvas canvas,
  Rect frame,
  _EdgeMarks marks, {
  required Color ink,
  required int seed,
}) {
  final level = MarkLine(marks.level, gap: 6, size: 10.5, missing: 0.04);
  final upright = MarkLine(marks.upright, gap: 9, size: 10.5);
  const fromCorner = Offset(7, 0);
  const belowCorner = Offset(0, 9);
  final edges = InkMarks.kept(canvas, weight: FontWeight.w400);
  for (final (side, (line, from, to)) in [
    (level, frame.topLeft + fromCorner, frame.topRight - fromCorner),
    (level, frame.bottomLeft + fromCorner, frame.bottomRight - fromCorner),
    (upright, frame.topLeft + belowCorner, frame.bottomLeft - belowCorner),
    (upright, frame.topRight + belowCorner, frame.bottomRight - belowCorner),
  ].indexed) {
    edges.strikeLine(line, from, to, ink: ink, seed: seed + side);
  }
  edges.dispose();

  final corners = InkMarks.kept(canvas, weight: FontWeight.w500);
  for (final corner in [
    frame.topLeft,
    frame.topRight,
    frame.bottomLeft,
    frame.bottomRight,
  ]) {
    corners.strike('+', corner, 11, ink);
  }
  corners.dispose();
}

/// Types a frame along the edges of its box, as [paintFrame] does.
class FramePainter extends CustomPainter {
  const FramePainter({
    required this.marks,
    required this.ink,
    required this.seed,
  });

  final FrameMarks marks;
  final Color ink;
  final int seed;

  @override
  void paint(Canvas canvas, Size size) => paintFrame(
    canvas,
    Offset.zero & size,
    marks: marks,
    ink: ink,
    seed: seed,
  );

  @override
  bool shouldRepaint(FramePainter old) =>
      marks != old.marks || ink != old.ink || seed != old.seed;
}
