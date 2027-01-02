import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'shrinking_sides.dart';

/// [children] side by side, or each on a line of its own when they do not fit
/// at the width they need.
class ButtonLines extends MultiChildRenderObjectWidget {
  const ButtonLines({
    super.key,
    required this.shareWidth,
    required this.spacing,
    this.minHeight = 0,
    this.narrows = false,
    this.firstOnTop = false,
    required super.children,
  }) : widths = null;

  /// [children] that begin at the left, each as wide as its entry in [widths],
  /// or as its label needs on one line where that is more. In less room each
  /// loses the same part of what it can spare, and they go on in more lines
  /// before a label is broken.
  const ButtonLines.fromLeft({
    super.key,
    required List<double> this.widths,
    required this.spacing,
    required super.children,
  }) : assert(widths.length == children.length, 'Each has a width.'),
       shareWidth = false,
       minHeight = 0,
       narrows = false,
       firstOnTop = true;

  /// The buttons below a list of what something deletes, on the page that
  /// offers it and in the question before it: on a compact layout they share
  /// the line, otherwise they stand at the right.
  const ButtonLines.underList({
    super.key,
    required bool isCompact,
    required super.children,
  }) : shareWidth = isCompact,
       spacing = isCompact ? 10 : 14,
       widths = null,
       minHeight = 48,
       narrows = false,
       firstOnTop = false;

  /// Whether those side by side are equally wide and fill the line. Otherwise
  /// they stand at the right, or with [widths] at the left.
  final bool shareWidth;

  /// How wide each is where there is room, null where each is as wide as it
  /// asks to be.
  final List<double>? widths;

  /// The room between two that stand side by side.
  final double spacing;

  /// How high each of them is at least.
  final double minHeight;

  /// Whether those that [shareWidth] stay side by side for as long as no label
  /// breaks, with less room beside it. Otherwise each has a line of its own as
  /// soon as one is narrower than it asks to be.
  final bool narrows;

  /// Whether the first is on top when each has a line of its own. Otherwise the
  /// last one is.
  final bool firstOnTop;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderButtonLines(
    shareWidth: shareWidth,
    widths: widths,
    spacing: spacing,
    minHeight: minHeight,
    narrows: narrows,
    firstOnTop: firstOnTop,
  );

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) =>
      (renderObject as _RenderButtonLines)
        ..shareWidth = shareWidth
        ..widths = widths
        ..spacing = spacing
        ..minHeight = minHeight
        ..narrows = narrows
        ..firstOnTop = firstOnTop;
}

class _ButtonPlace extends ContainerBoxParentData<RenderBox> {}

class _RenderButtonLines extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _ButtonPlace>,
        RenderBoxContainerDefaultsMixin<RenderBox, _ButtonPlace> {
  _RenderButtonLines({
    required bool shareWidth,
    required List<double>? widths,
    required double spacing,
    required double minHeight,
    required bool narrows,
    required bool firstOnTop,
  }) : _shareWidth = shareWidth,
       _widths = widths,
       _spacing = spacing,
       _minHeight = minHeight,
       _narrows = narrows,
       _firstOnTop = firstOnTop;

  static const _lineSpacing = 8.0;

  bool _shareWidth;
  set shareWidth(bool value) {
    if (value == _shareWidth) return;
    _shareWidth = value;
    markNeedsLayout();
  }

  List<double>? _widths;
  set widths(List<double>? value) {
    if (listEquals(value, _widths)) return;
    _widths = value;
    markNeedsLayout();
  }

  double _spacing;
  set spacing(double value) {
    if (value == _spacing) return;
    _spacing = value;
    markNeedsLayout();
  }

  double _minHeight;
  set minHeight(double value) {
    if (value == _minHeight) return;
    _minHeight = value;
    markNeedsLayout();
  }

  bool _narrows;
  set narrows(bool value) {
    if (value == _narrows) return;
    _narrows = value;
    markNeedsLayout();
  }

  bool _firstOnTop;
  set firstOnTop(bool value) {
    if (value == _firstOnTop) return;
    _firstOnTop = value;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _ButtonPlace) child.parentData = _ButtonPlace();
  }

  @override
  void performLayout() {
    final buttons = getChildrenAsList();
    size = constraints.constrain(switch (_widths) {
      null => _layOutAsAsked(buttons),
      final widths => _layOutFromLeft(buttons, widths),
    });
  }

  Size _layOutAsAsked(List<RenderBox> buttons) {
    final width = constraints.maxWidth;
    final gaps = _spacing * (buttons.length - 1);
    final share = (width - gaps) / buttons.length;

    final loose = BoxConstraints(maxWidth: width, minHeight: _minHeight);
    for (final button in buttons) {
      button.layout(loose, parentUsesSize: true);
    }
    final needed = buttons.fold(gaps, (sum, button) => sum + button.size.width);
    final fit = _shareWidth
        ? buttons.every((button) => _leastWidthOf(button) <= share)
        : needed <= width;

    if (_shareWidth || !fit) {
      final each = loose.tighten(width: fit ? share : width);
      for (final button in buttons) {
        button.layout(each, parentUsesSize: true);
      }
    }
    final height = fit
        ? _placeInLine(buttons, left: _shareWidth ? 0 : width - needed)
        : _stack(_firstOnTop ? buttons : buttons.reversed);
    return Size(width, height);
  }

  /// How narrow [button] may be beside the others.
  double _leastWidthOf(RenderBox button) =>
      _narrows ? leastUnbrokenWidthOf(button) : button.size.width;

  Size _layOutFromLeft(List<RenderBox> buttons, List<double> widths) {
    final room = constraints.maxWidth;
    final gaps = _spacing * (buttons.length - 1);
    final least = [
      for (final button in buttons)
        math.max(
          button.getMinIntrinsicWidth(double.infinity),
          leastUnbrokenWidthOf(button),
        ),
    ];
    final spares = [
      for (final (index, width) in widths.indexed)
        math.max(0.0, width - least[index]),
    ];
    final spare = spares.fold(0.0, (sum, spare) => sum + spare);
    final missing =
        least.fold(gaps + spare, (sum, width) => sum + width) - room;
    final fit = missing <= spare;
    final lost = fit && missing > 0 ? missing / spare : 0.0;

    for (final (index, button) in buttons.indexed) {
      final width = least[index] + (1 - lost) * spares[index];
      button.layout(
        BoxConstraints.tightFor(width: math.min(width, room)),
        parentUsesSize: true,
      );
    }
    final height = fit
        ? _placeInLine(buttons, left: 0)
        : _placeInLines(buttons, room: room);
    final ends = buttons.map(
      (button) => _placeOf(button).offset.dx + button.size.width,
    );
    return Size(ends.reduce(math.max), height);
  }

  /// Puts [buttons] side by side from [left] on, and answers how high they are.
  double _placeInLine(List<RenderBox> buttons, {required double left}) {
    final height = buttons.map((button) => button.size.height).reduce(math.max);
    var x = left;
    for (final button in buttons) {
      _placeOf(button).offset = Offset(x, (height - button.size.height) / 2);
      x += button.size.width + _spacing;
    }
    return height;
  }

  /// Puts [buttons] in lines from the left, as many in each as have the [room],
  /// and answers how high they are together.
  double _placeInLines(List<RenderBox> buttons, {required double room}) {
    var (x, y, lineHeight) = (0.0, 0.0, 0.0);
    for (final button in buttons) {
      if (x > 0 && x + button.size.width > room) {
        (x, y, lineHeight) = (0, y + lineHeight + _lineSpacing, 0);
      }
      _placeOf(button).offset = Offset(x, y);
      x += button.size.width + _spacing;
      lineHeight = math.max(lineHeight, button.size.height);
    }
    return y + lineHeight;
  }

  /// Puts [buttons] below each other, the first one on top, and answers how
  /// high they are together.
  double _stack(Iterable<RenderBox> buttons) {
    var y = 0.0;
    for (final button in buttons) {
      _placeOf(button).offset = Offset(0, y);
      y += button.size.height + _lineSpacing;
    }
    return y - _lineSpacing;
  }

  _ButtonPlace _placeOf(RenderBox button) => button.parentData! as _ButtonPlace;

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);
}
