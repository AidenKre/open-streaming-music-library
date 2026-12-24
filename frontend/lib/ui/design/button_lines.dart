import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// [children] side by side, or each on a line of its own when they do not fit
/// at the width they need. Then the last one is on top, or the first of those
/// that begin at the left.
class ButtonLines extends MultiChildRenderObjectWidget {
  const ButtonLines({
    super.key,
    required this.shareWidth,
    required this.spacing,
    this.minHeight = 0,
    required super.children,
  }) : widths = null;

  /// [children] that begin at the left, each as wide as its entry in [widths],
  /// or as its longest word needs where that is more. In less room each loses
  /// the same part of what it can spare, and they have a line each before a
  /// word is broken.
  const ButtonLines.fromLeft({
    super.key,
    required List<double> this.widths,
    required this.spacing,
    required super.children,
  }) : assert(widths.length == children.length, 'Each has a width.'),
       shareWidth = false,
       minHeight = 0;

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

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderButtonLines(
    shareWidth: shareWidth,
    widths: widths,
    spacing: spacing,
    minHeight: minHeight,
  );

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) =>
      (renderObject as _RenderButtonLines)
        ..shareWidth = shareWidth
        ..widths = widths
        ..spacing = spacing
        ..minHeight = minHeight;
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
  }) : _shareWidth = shareWidth,
       _widths = widths,
       _spacing = spacing,
       _minHeight = minHeight;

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
    final widths = [for (final button in buttons) button.size.width];
    final needed = widths.fold(gaps, (sum, width) => sum + width);
    final fit = _shareWidth
        ? widths.every((width) => width <= share)
        : needed <= width;

    if (_shareWidth || !fit) {
      final each = loose.tighten(width: fit ? share : width);
      for (final button in buttons) {
        button.layout(each, parentUsesSize: true);
      }
    }
    final height = fit
        ? _placeInLine(buttons, left: _shareWidth ? 0 : width - needed)
        : _stack(buttons.reversed);
    return Size(width, height);
  }

  Size _layOutFromLeft(List<RenderBox> buttons, List<double> widths) {
    final room = constraints.maxWidth;
    final gaps = _spacing * (buttons.length - 1);
    final least = [
      for (final button in buttons)
        button.getMinIntrinsicWidth(double.infinity),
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
    final height = fit ? _placeInLine(buttons, left: 0) : _stack(buttons);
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
