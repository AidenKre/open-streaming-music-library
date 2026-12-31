import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'page_scroll.dart';

/// [sliver], the body of a page. Below a header with an end of the page's own
/// it scrolls as if it were at least as high as the window without the slim
/// head. So that header can always be scrolled away, however short the list
/// is, and the list then begins right below the slim head.
class LeastScrollHeight extends SingleChildRenderObjectWidget {
  const LeastScrollHeight({
    super.key,
    required this.head,
    required Widget sliver,
  }) : super(child: sliver);

  /// Of the head above, which is laid out before the [sliver].
  final PageHeadExtents head;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderLeastScrollHeight(head, MediaQuery.paddingOf(context).bottom);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) =>
      (renderObject as _RenderLeastScrollHeight)
        ..head = head
        ..roomBelow = MediaQuery.paddingOf(context).bottom;
}

class _RenderLeastScrollHeight extends RenderProxySliver {
  _RenderLeastScrollHeight(this._head, this._roomBelow);

  PageHeadExtents _head;
  set head(PageHeadExtents value) {
    if (value == _head) return;
    _head = value;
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
    final covered = _head.withSlimHead;
    if (covered == null || !_head.hasOwnEnd) return;
    if (own.scrollOffsetCorrection != null) return;
    final least = constraints.viewportMainAxisExtent - covered - _roomBelow;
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
