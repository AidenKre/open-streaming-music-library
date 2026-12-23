import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'motion.dart';
import 'osml_theme.dart';
import 'text_scale_cap.dart';
import 'tokens.dart';
import 'typed_character.dart';

const _rest = 3.0;
const _easing = 0.5;

/// Pixels in a second, and pixels, at the body step.
const _speed = 22.0;
const _gap = 56.0;

/// The time from one start of a scrolling line to the next: it rests 3 s, then
/// glides left by its [textWidth] and a gap of 56 px, at 22 px/s and with half
/// a second to get up to speed and half a second to stop.
///
/// The gap and the speed are those of [pace] 1, the body step, and grow with
/// it.
Duration marqueeCycle({required double textWidth, double pace = 1}) => Duration(
  microseconds:
      ((_rest + _glideTime(textWidth, pace)) * Duration.microsecondsPerSecond)
          .round(),
);

/// The pixels a line glides until its start has come round.
double _glideLength(double textWidth, double pace) => textWidth + _gap * pace;

/// The seconds it takes for that.
double _glideTime(double textWidth, double pace) =>
    _glideLength(textWidth, pace) / (_speed * pace) + _easing;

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
}) {
  final round = cycle ?? marqueeCycle(textWidth: textWidth, pace: pace);
  final inRound = time.inMicroseconds % round.inMicroseconds;
  final gliding = inRound / Duration.microsecondsPerSecond - _rest;
  final left = _glideTime(textWidth, pace) - gliding;
  final speed = _speed * pace;
  if (gliding <= 0) return 0;
  if (left <= 0) return _glideLength(textWidth, pace);
  if (gliding < _easing) return _easedGlide(gliding, speed);
  if (left < _easing) {
    return _glideLength(textWidth, pace) - _easedGlide(left, speed);
  }
  return speed * (gliding - _easing / 2);
}

/// How far a line has gone [seconds] after it began to move, while it gets up
/// to [speed] along half a cosine.
double _easedGlide(double seconds, double speed) =>
    speed / 2 * (seconds - _easing / pi * sin(pi * seconds / _easing));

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
  Widget build(BuildContext context) => OsmlTextScaleCap(
    child: LayoutBuilder(
      builder: (context, constraints) {
        final letters = [for (final line in lines) _Letters.of(context, line)];
        final longest = letters.map((line) => line.size.width).reduce(max);
        final room = min(longest, constraints.maxWidth);
        final tooLong = letters.where((line) => line.size.width > room);
        final cycle = tooLong
            .map((line) => line.cycle)
            .fold(Duration.zero, (a, b) => a > b ? a : b);
        final moves = OsmlMotion.allowedOf(context);

        return MotionClock(
          key: ValueKey([for (final line in lines) line.text].join('\n')),
          runs: tooLong.isNotEmpty,
          builder: (context, time) => Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: spacing,
            children: [
              for (final line in letters)
                Semantics(
                  label: line.text,
                  excludeSemantics: true,
                  child: SizedBox(
                    width: room,
                    height: line.size.height,
                    child: line.size.width <= room
                        ? _Print(line)
                        : moves
                        ? _ScrollingPrint(line, time: time, cycle: cycle)
                        : _Print(line.cutTo(room)),
                  ),
                ),
            ],
          ),
        );
      },
    ),
  );
}

/// A line with everything its size depends on.
class _Letters {
  _Letters(
    this.text, {
    required this.step,
    required this.style,
    required this.horizontalScale,
    required this.pace,
    required this.textScaler,
    required this.textDirection,
  });

  factory _Letters.of(BuildContext context, MarqueeLine line) {
    final osml = context.osml;
    final step = osml.type(line.step);
    return _Letters(
      line.text,
      step: line.step,
      style: TextStyle(
        color: osml.color(.text),
      ).merge(DefaultTextStyle.of(context).style).merge(step).merge(line.style),
      horizontalScale: osml.horizontalScale(line.step),
      pace: max(1, step.fontSize! / osml.type(.body).fontSize!),
      textScaler: MediaQuery.textScalerOf(context),
      textDirection: Directionality.of(context),
    );
  }

  final String text;
  final OsmlType step;
  final TextStyle style;
  final double horizontalScale;
  final double pace;
  final TextScaler textScaler;
  final TextDirection textDirection;

  /// The size the whole text is drawn at.
  late final Size size = _laidOut(
    text,
    (painter) => Size(painter.width * horizontalScale, painter.height),
  );

  double get fontSize => textScaler.scale(style.fontSize!);

  Duration get cycle => marqueeCycle(textWidth: size.width, pace: pace);

  double shiftAt(Duration time, Duration cycle) =>
      marqueeShift(time, textWidth: size.width, pace: pace, cycle: cycle);

  /// The line with as much of its start as fits in [room] before a '…'.
  _Letters cutTo(double room) {
    final end = _laidOut(
      text,
      (painter) => painter
          .getPositionForOffset(Offset(room / horizontalScale, 0))
          .offset,
    );
    var kept = text.substring(0, end).characters;
    while (true) {
      final cut = _withText('${kept.string.trimRight()}…');
      if (kept.isEmpty || cut.size.width <= room) return cut;
      kept = kept.skipLast(1);
    }
  }

  _Letters _withText(String text) => _Letters(
    text,
    step: step,
    style: style,
    horizontalScale: horizontalScale,
    pace: pace,
    textScaler: textScaler,
    textDirection: textDirection,
  );

  T _laidOut<T>(String text, T Function(TextPainter painter) read) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textScaler: textScaler,
      textDirection: textDirection,
      maxLines: 1,
    )..layout();
    final result = read(painter);
    painter.dispose();
    return result;
  }
}

/// The letters of a line at their horizontal scale, from the left.
class _Print extends StatelessWidget {
  const _Print(this.line);

  final _Letters line;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.topLeft,
    child: SizedBox.fromSize(
      size: line.size,
      child: FittedBox(
        fit: BoxFit.fill,
        child: Text(line.text, style: line.style, softWrap: false, maxLines: 1),
      ),
    ),
  );
}

/// A line too long for its box at [time], with the columns beside it.
class _ScrollingPrint extends StatelessWidget {
  const _ScrollingPrint(this.line, {required this.time, required this.cycle});

  final _Letters line;
  final ValueListenable<Duration> time;
  final Duration cycle;

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: CustomPaint(
      painter: _Columns(
        line,
        time: time,
        cycle: cycle,
        muted: context.osml.color(.textMuted),
      ),
      child: Flow(
        delegate: _Glide(line, time: time, cycle: cycle),
        children: [_Print(line), _Print(line)],
      ),
    ),
  );
}

/// Moves a line left, with a second print of it behind the gap.
class _Glide extends FlowDelegate {
  _Glide(this.line, {required this.time, required this.cycle})
    : super(repaint: time);

  final _Letters line;
  final ValueListenable<Duration> time;
  final Duration cycle;

  @override
  BoxConstraints getConstraintsForChild(int i, BoxConstraints constraints) =>
      BoxConstraints.tight(line.size);

  @override
  void paintChildren(FlowPaintingContext context) {
    final first = -line.shiftAt(time.value, cycle);
    final second = first + _glideLength(line.size.width, line.pace);
    for (final (print, left) in [first, second].indexed) {
      if (left >= context.size.width || left <= -line.size.width) continue;
      context.paintChild(
        print,
        transform: Matrix4.translationValues(left, 0, 0),
      );
    }
  }

  @override
  bool shouldRelayout(_Glide oldDelegate) => line.size != oldDelegate.line.size;

  @override
  bool shouldRepaint(_Glide oldDelegate) =>
      line.size != oldDelegate.line.size ||
      line.pace != oldDelegate.line.pace ||
      time != oldDelegate.time ||
      cycle != oldDelegate.cycle;
}

/// The columns of ':' beside a line that scrolls.
class _Columns extends CustomPainter {
  _Columns(
    this.line, {
    required this.time,
    required this.cycle,
    required this.muted,
  }) : super(repaint: time);

  final _Letters line;
  final ValueListenable<Duration> time;
  final Duration cycle;
  final Color muted;

  static const _fromBox = 4.0;

  @override
  void paint(Canvas canvas, Size size) {
    final shift = line.shiftAt(time.value, cycle);
    if (shift > 0.5 && shift < line.size.width - 0.5) {
      _type(canvas, -_fromBox);
    }
    _type(canvas, size.width + _fromBox);
  }

  void _type(Canvas canvas, double x) {
    final (:size, :color, :places) = switch (line.step.typeface) {
      OsmlTypeface.text => _besideText(),
      OsmlTypeface.headline => _besideHeadline(),
    };
    for (final y in places) {
      typeCharacter(
        canvas,
        ':',
        Offset(x, y),
        size: size,
        weight: FontWeight.w600,
        color: color,
      );
    }
  }

  /// A fainter column as high as the letters. In a step larger than body its
  /// marks stay as small as in body, for they have to stand beside the box.
  _Column _besideText() {
    final pitch = 0.395 * line.fontSize;
    final color = line.style.color!;
    return (
      size: pitch / 0.75 / line.pace,
      color: color.withValues(alpha: color.a * 0.6),
      places: [pitch, 2 * pitch, 3 * pitch],
    );
  }

  /// Beside a headline the marks stay small, and more of them fill its height.
  _Column _besideHeadline() => (
    size: 10,
    color: muted,
    places: [
      for (var y = 0.13 * line.fontSize; y < 1.23 * line.fontSize; y += 10) y,
    ],
  );

  @override
  bool shouldRepaint(_Columns oldDelegate) =>
      line.size != oldDelegate.line.size ||
      line.style != oldDelegate.line.style ||
      line.fontSize != oldDelegate.line.fontSize ||
      line.step != oldDelegate.line.step ||
      time != oldDelegate.time ||
      cycle != oldDelegate.cycle ||
      muted != oldDelegate.muted;
}

typedef _Column = ({double size, Color color, List<double> places});
