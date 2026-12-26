import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

// The measures here are from the approved drawing: see tokens.dart.

/// Room of [widest] at the left and at the right of [child]. Where the child
/// would have to break its lines for that, both sides shrink, down to 6 pixels.
/// In a wider place the child stands in the middle.
class ShrinkingSides extends StatelessWidget {
  const ShrinkingSides({
    super.key,
    required this.widest,
    this.fillsWidth = false,
    this.mark,
    required this.child,
  });

  final double widest;

  /// Whether [child] is made as wide as the place between the sides.
  final bool fillsWidth;

  /// Stands in the middle of the side before [child], smaller where it has no
  /// room there. Where [widest] is 0, it stands past the edge. It takes no
  /// room.
  final Widget? mark;

  final Widget child;

  @override
  Widget build(BuildContext context) => _Sides(
    widest: widest,
    fillsWidth: fillsWidth,
    mark: mark == null ? null : FittedBox(fit: .scaleDown, child: mark),
    child: child,
  );
}

/// The least width at which [part], a button or another part around
/// [ShrinkingSides], keeps each of its lines whole: that at which the sides
/// have shrunk all the way.
double leastUnbrokenWidthOf(RenderBox part) {
  _RenderShrinkingSides? sides;
  void look(RenderObject inside) {
    if (inside is _RenderShrinkingSides) sides = inside;
    if (sides == null) inside.visitChildren(look);
  }

  look(part);
  return part.getMaxIntrinsicWidth(double.infinity) - (sides?._canShrink ?? 0);
}

enum _Slot { child, mark }

class _Sides extends SlottedMultiChildRenderObjectWidget<_Slot, RenderBox> {
  const _Sides({
    required this.widest,
    required this.fillsWidth,
    required this.mark,
    required this.child,
  });

  final double widest;
  final bool fillsWidth;
  final Widget? mark;
  final Widget child;

  @override
  Iterable<_Slot> get slots => _Slot.values;

  @override
  Widget? childForSlot(_Slot slot) => switch (slot) {
    .child => child,
    .mark => mark,
  };

  @override
  _RenderShrinkingSides createRenderObject(BuildContext context) =>
      _RenderShrinkingSides(widest, fillsWidth: fillsWidth);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderShrinkingSides renderObject,
  ) => renderObject
    ..widest = widest
    ..fillsWidth = fillsWidth;
}

class _RenderShrinkingSides extends RenderBox
    with SlottedContainerRenderObjectMixin<_Slot, RenderBox> {
  _RenderShrinkingSides(this._widest, {required bool fillsWidth})
    : _fillsWidth = fillsWidth;

  double _widest;

  set widest(double widest) {
    if (widest == _widest) return;
    _widest = widest;
    markNeedsLayout();
  }

  bool _fillsWidth;

  set fillsWidth(bool fillsWidth) {
    if (fillsWidth == _fillsWidth) return;
    _fillsWidth = fillsWidth;
    markNeedsLayout();
  }

  RenderBox get _child => childForSlot(.child)!;

  double get _narrowest => math.min(6, _widest);

  /// How much narrower both sides together can become, but for the hair that
  /// [_sidesIn] leaves the child.
  double get _canShrink => 2 * (_widest - _narrowest - precisionErrorTolerance);

  EdgeInsets _sidesIn(double width) {
    final needed = _child.getMaxIntrinsicWidth(double.infinity);
    // A child that is given a hair less than it needs breaks its lines.
    final left = (width - needed) / 2 - precisionErrorTolerance;
    return EdgeInsets.symmetric(
      horizontal: clampDouble(left, _narrowest, _widest),
    );
  }

  BoxConstraints _insideOf(BoxConstraints constraints, EdgeInsets sides) {
    final inside = constraints.deflate(sides);
    return _fillsWidth ? inside : inside.copyWith(minWidth: 0);
  }

  @override
  double computeMinIntrinsicWidth(double height) =>
      _child.getMinIntrinsicWidth(height) + 2 * _narrowest;

  @override
  double computeMaxIntrinsicWidth(double height) =>
      _child.getMaxIntrinsicWidth(height) + 2 * _widest;

  @override
  double computeMinIntrinsicHeight(double width) =>
      _child.getMinIntrinsicHeight(_roomIn(width));

  @override
  double computeMaxIntrinsicHeight(double width) =>
      _child.getMaxIntrinsicHeight(_roomIn(width));

  double _roomIn(double width) =>
      math.max(0, width - _sidesIn(width).horizontal);

  @override
  Size computeDryLayout(BoxConstraints constraints) {
    final sides = _sidesIn(constraints.maxWidth);
    final inside = _child.getDryLayout(_insideOf(constraints, sides));
    return constraints.constrain(sides.inflateSize(inside));
  }

  @override
  void performLayout() {
    final sides = _sidesIn(constraints.maxWidth);
    _child.layout(_insideOf(constraints, sides), parentUsesSize: true);
    size = constraints.constrain(sides.inflateSize(_child.size));
    final left = (size.width - _child.size.width) / 2;
    _place(_child, Offset(left, 0));

    final mark = childForSlot(.mark);
    if (mark == null) return;
    final side = math.min(left, _widest);
    mark.layout(
      BoxConstraints(maxWidth: _widest == 0 ? double.infinity : side),
      parentUsesSize: true,
    );
    // Past the edge only the blank rim of its cell lies over the child.
    final blank = _widest == 0
        ? -0.06 * mark.size.width
        : (side - mark.size.width) / 2;
    _place(
      mark,
      Offset(
        left - blank - mark.size.width,
        (_child.size.height - mark.size.height) / 2,
      ),
    );
  }

  void _place(RenderBox part, Offset at) =>
      (part.parentData! as BoxParentData).offset = at;

  @override
  void paint(PaintingContext context, Offset offset) {
    for (final part in children) {
      final at = (part.parentData! as BoxParentData).offset;
      context.paintChild(part, offset + at);
    }
  }
}
