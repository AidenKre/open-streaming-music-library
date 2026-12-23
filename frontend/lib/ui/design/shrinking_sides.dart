import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Room of [widest] at the left and at the right of [child]. Where the child
/// would have to break its lines for that, both sides shrink, down to 6 pixels.
class ShrinkingSides extends SingleChildRenderObjectWidget {
  const ShrinkingSides({
    super.key,
    required this.widest,
    required Widget super.child,
  });

  final double widest;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderShrinkingSides(widest);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) =>
      (renderObject as _RenderShrinkingSides).widest = widest;
}

class _RenderShrinkingSides extends RenderShiftedBox {
  _RenderShrinkingSides(this._widest) : super(null);

  double _widest;

  set widest(double widest) {
    if (widest == _widest) return;
    _widest = widest;
    markNeedsLayout();
  }

  double get _narrowest => math.min(6, _widest);

  EdgeInsets _sidesIn(double width) {
    final needed = child!.getMaxIntrinsicWidth(double.infinity);
    // A child that is given a hair less than it needs breaks its lines.
    final left = (width - needed) / 2 - precisionErrorTolerance;
    return EdgeInsets.symmetric(
      horizontal: clampDouble(left, _narrowest, _widest),
    );
  }

  @override
  double computeMinIntrinsicWidth(double height) =>
      child!.getMinIntrinsicWidth(height) + 2 * _narrowest;

  @override
  double computeMaxIntrinsicWidth(double height) =>
      child!.getMaxIntrinsicWidth(height) + 2 * _widest;

  @override
  double computeMinIntrinsicHeight(double width) =>
      child!.getMinIntrinsicHeight(_roomIn(width));

  @override
  double computeMaxIntrinsicHeight(double width) =>
      child!.getMaxIntrinsicHeight(_roomIn(width));

  double _roomIn(double width) =>
      math.max(0, width - _sidesIn(width).horizontal);

  @override
  Size computeDryLayout(BoxConstraints constraints) {
    final sides = _sidesIn(constraints.maxWidth);
    final inside = child!.getDryLayout(constraints.deflate(sides));
    return constraints.constrain(sides.inflateSize(inside));
  }

  @override
  void performLayout() {
    final sides = _sidesIn(constraints.maxWidth);
    child!.layout(constraints.deflate(sides), parentUsesSize: true);
    (child!.parentData! as BoxParentData).offset = sides.topLeft;
    size = constraints.constrain(sides.inflateSize(child!.size));
  }
}
