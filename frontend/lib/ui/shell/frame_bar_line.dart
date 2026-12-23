import 'dart:math';
import 'dart:ui' show lerpDouble;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// A part of a [FrameBarLine].
@immutable
class BarLinePart {
  const BarLinePart(this.child, {this.gap = 0, double? leastGap})
    : leastGap = leastGap ?? gap;

  final Widget child;

  /// The room before it, and how little that may become in a narrow line.
  final double gap;
  final double leastGap;
}

/// The parts of a bar in one line, each at its own width and in the middle of
/// the height: [start] at the left end, [end] and then [extras] at the right
/// end.
///
/// Where they do not fit, first all gaps shrink alike. Then the last of the
/// [extras] is left out, and the one before it. One that is left out keeps its
/// state, but is not drawn, takes no press and no focus and is hidden from a
/// screen reader.
class FrameBarLine extends StatefulWidget {
  const FrameBarLine({
    super.key,
    required this.start,
    required this.end,
    required this.extras,
  });

  final List<BarLinePart> start;
  final List<BarLinePart> end;
  final List<BarLinePart> extras;

  @override
  State<FrameBarLine> createState() => _FrameBarLineState();
}

class _FrameBarLineState extends State<FrameBarLine> {
  int _leftOut = 0;

  @override
  Widget build(BuildContext context) {
    final extras = widget.extras;
    return _Line(
      gaps: [
        for (final part in [...widget.start, ...widget.end, ...extras])
          (widest: part.gap, least: part.leastGap),
      ],
      startCount: widget.start.length,
      extraCount: extras.length,
      onLeftOut: (count) {
        if (mounted) setState(() => _leftOut = count);
      },
      children: [
        for (final part in widget.start) part.child,
        for (final part in widget.end) part.child,
        for (final (index, part) in extras.indexed)
          ExcludeFocus(
            excluding: index >= extras.length - _leftOut,
            child: part.child,
          ),
      ],
    );
  }
}

typedef _Gap = ({double widest, double least});

class _Line extends MultiChildRenderObjectWidget {
  const _Line({
    required this.gaps,
    required this.startCount,
    required this.extraCount,
    required this.onLeftOut,
    required super.children,
  });

  final List<_Gap> gaps;
  final int startCount;
  final int extraCount;
  final ValueChanged<int> onLeftOut;

  @override
  _RenderLine createRenderObject(BuildContext context) => _RenderLine(this);

  @override
  void updateRenderObject(BuildContext context, _RenderLine renderObject) =>
      renderObject.line = this;
}

class _PartData extends ContainerBoxParentData<RenderBox> {}

class _RenderLine extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _PartData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _PartData> {
  _RenderLine(this._line);

  /// The least room between the parts at the left and those at the right.
  static const _leastMiddle = 8.0;

  _Line _line;

  set line(_Line line) {
    _line = line;
    markNeedsLayout();
  }

  /// The parts that are not left out.
  List<RenderBox> _shown = const [];
  int _toldLeftOut = 0;

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _PartData) child.parentData = _PartData();
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.biggest;

  @override
  void performLayout() {
    size = constraints.biggest;
    final parts = getChildrenAsList();
    for (final part in parts) {
      part.layout(BoxConstraints(maxHeight: size.height), parentUsesSize: true);
    }

    final fixed = parts.length - _line.extraCount;
    var count = parts.length;
    while (count > fixed &&
        _widthOf(parts.take(count), shrink: 1) > size.width) {
      count--;
    }
    _shown = parts.sublist(0, count);
    _place();
    markNeedsSemanticsUpdate();
    _tellLeftOut();
  }

  /// The gap before the part at [index], [shrink] of the way to its least.
  double _gapBefore(int index, double shrink) {
    if (index == _line.startCount) return _leastMiddle;
    final gap = _line.gaps[index];
    return lerpDouble(gap.widest, gap.least, shrink)!;
  }

  double _widthOf(Iterable<RenderBox> parts, {required double shrink}) => [
    for (final (index, part) in parts.indexed)
      _gapBefore(index, shrink) + part.size.width,
  ].fold(0, (sum, width) => sum + width);

  void _place() {
    final widest = _widthOf(_shown, shrink: 0);
    final least = _widthOf(_shown, shrink: 1);
    final shrink = widest <= size.width || widest == least
        ? 0.0
        : min(1.0, (widest - size.width) / (widest - least));
    final middle = max(0.0, size.width - widest);

    var left = 0.0;
    for (final (index, part) in _shown.indexed) {
      left += _gapBefore(index, shrink);
      if (index == _line.startCount) left += middle;
      (part.parentData! as _PartData).offset = Offset(
        left,
        (size.height - part.size.height) / 2,
      );
      left += part.size.width;
    }
  }

  void _tellLeftOut() {
    final leftOut = childCount - _shown.length;
    if (leftOut == _toldLeftOut) return;
    _toldLeftOut = leftOut;
    final tell = _line.onLeftOut;
    SchedulerBinding.instance.addPostFrameCallback((_) => tell(leftOut));
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    for (final part in _shown) {
      context.paintChild(part, offset + (part.parentData! as _PartData).offset);
    }
  }

  @override
  bool paintsChild(RenderBox child) => _shown.contains(child);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      _shown.any(
        (part) => result.addWithPaintOffset(
          offset: (part.parentData! as _PartData).offset,
          position: position,
          hitTest: (result, position) =>
              part.hitTest(result, position: position),
        ),
      );

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) =>
      _shown.forEach(visitor);
}
