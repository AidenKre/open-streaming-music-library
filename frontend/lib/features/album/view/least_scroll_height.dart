import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// [sliver], which scrolls as if it were at least as high as the window without
/// the [covered] pixels at its top. So the header above it can always be
/// scrolled away, however short the list is.
class LeastScrollHeight extends SingleChildRenderObjectWidget {
  const LeastScrollHeight({
    super.key,
    required this.covered,
    required Widget sliver,
  }) : super(child: sliver);

  final double covered;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderLeastScrollHeight(covered, MediaQuery.paddingOf(context).bottom);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) =>
      (renderObject as _RenderLeastScrollHeight)
        ..covered = covered
        ..roomBelow = MediaQuery.paddingOf(context).bottom;
}

class _RenderLeastScrollHeight extends RenderProxySliver {
  _RenderLeastScrollHeight(this._covered, this._roomBelow);

  double _covered;
  set covered(double value) {
    if (value == _covered) return;
    _covered = value;
    markNeedsLayout();
  }

  /// What the page has after this.
  double _roomBelow;
  set roomBelow(double value) {
    if (value == _roomBelow) return;
    _roomBelow = value;
    markNeedsLayout();
  }

  @override
  void performLayout() {
    super.performLayout();
    final own = geometry!;
    if (own.scrollOffsetCorrection != null) return;
    final least = constraints.viewportMainAxisExtent - _covered - _roomBelow;
    if (own.scrollExtent >= least) return;
    final inSight = calculatePaintOffset(constraints, from: 0, to: least);
    geometry = own.copyWith(
      scrollExtent: least,
      paintExtent: math.max(own.paintExtent, inSight),
      layoutExtent: math.max(own.layoutExtent, inSight),
      maxPaintExtent: math.max(own.maxPaintExtent, least),
      hitTestExtent: own.hitTestExtent,
      cacheExtent: math.max(
        own.cacheExtent,
        calculateCacheOffset(constraints, from: 0, to: least),
      ),
    );
  }
}
