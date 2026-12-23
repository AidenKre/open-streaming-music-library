import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// [children] side by side, or each on a line of its own when they do not fit
/// at the width they need.
class ButtonLines extends MultiChildRenderObjectWidget {
  const ButtonLines({
    super.key,
    required this.shareWidth,
    required this.spacing,
    this.minHeight = 0,
    this.give = EdgeInsets.zero,
    this.firstOnTop = false,
    required super.children,
  });

  /// Whether those side by side are equally wide and fill the line. Otherwise
  /// they stand at the right.
  final bool shareWidth;

  /// The room between two that stand side by side.
  final double spacing;

  /// How high each of them is at least.
  final double minHeight;

  /// How much of its sides a button may lose before each has a line of its own,
  /// as `ButtonSize.give`. Only where they [shareWidth].
  final EdgeInsets give;

  /// Whether the first is on top when each has a line of its own. Otherwise the
  /// last one is.
  final bool firstOnTop;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderButtonLines(
    shareWidth: shareWidth,
    spacing: spacing,
    minHeight: minHeight,
    give: give,
    firstOnTop: firstOnTop,
  );

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) =>
      (renderObject as _RenderButtonLines)
        ..shareWidth = shareWidth
        ..spacing = spacing
        ..minHeight = minHeight
        ..give = give
        ..firstOnTop = firstOnTop;
}

class _ButtonPlace extends ContainerBoxParentData<RenderBox> {}

class _RenderButtonLines extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _ButtonPlace>,
        RenderBoxContainerDefaultsMixin<RenderBox, _ButtonPlace> {
  _RenderButtonLines({
    required bool shareWidth,
    required double spacing,
    required double minHeight,
    required EdgeInsets give,
    required bool firstOnTop,
  }) : _shareWidth = shareWidth,
       _spacing = spacing,
       _minHeight = minHeight,
       _give = give,
       _firstOnTop = firstOnTop;

  static const _lineSpacing = 8.0;

  bool _shareWidth;
  set shareWidth(bool value) {
    if (value == _shareWidth) return;
    _shareWidth = value;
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

  EdgeInsets _give;
  set give(EdgeInsets value) {
    if (value == _give) return;
    _give = value;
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
    final width = constraints.maxWidth;
    final buttons = getChildrenAsList();
    final gaps = _spacing * (buttons.length - 1);
    final share = (width - gaps) / buttons.length;

    final loose = BoxConstraints(maxWidth: width, minHeight: _minHeight);
    for (final button in buttons) {
      button.layout(loose, parentUsesSize: true);
    }
    final widths = [for (final button in buttons) button.size.width];
    final fit = _shareWidth
        ? widths.every((width) => width - _give.horizontal <= share)
        : widths.fold(gaps, (sum, width) => sum + width) <= width;

    if (_shareWidth || !fit) {
      final each = loose.tighten(width: fit ? share : width);
      for (final button in buttons) {
        button.layout(each, parentUsesSize: true);
      }
    }
    final height = fit ? _placeInLine(buttons, width) : _stack(buttons);
    size = constraints.constrain(Size(width, height));
  }

  /// Puts [buttons] side by side up to [right], and answers how high they are.
  double _placeInLine(List<RenderBox> buttons, double right) {
    final height = buttons.map((button) => button.size.height).reduce(math.max);
    var x = right;
    for (final button in buttons.reversed) {
      x -= button.size.width;
      _placeOf(button).offset = Offset(x, (height - button.size.height) / 2);
      x -= _spacing;
    }
    return height;
  }

  /// Puts [buttons] below each other and answers how high they are together.
  double _stack(List<RenderBox> buttons) {
    var y = 0.0;
    for (final button in _firstOnTop ? buttons : buttons.reversed) {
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
