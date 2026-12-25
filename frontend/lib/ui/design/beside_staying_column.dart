import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// A sliver with the box [column], [columnWidth] wide, at its left and [sliver]
/// in the rest of the width. It is as long as the longer of the two.
///
/// The [column] scrolls up to the top of the window and stays there until the
/// end of this sliver. Where it is higher than the window, less the bottom
/// padding of [MediaQuery], it scrolls with the rest, so that all of it can be
/// reached.
class BesideStayingColumn extends StatelessWidget {
  const BesideStayingColumn({
    super.key,
    required this.columnWidth,
    required this.column,
    required this.sliver,
  });

  final double columnWidth;
  final Widget column;
  final Widget sliver;

  @override
  Widget build(BuildContext context) => _CorrectedAsItsSlivers(
    group: SliverCrossAxisGroup(
      slivers: [
        SliverConstrainedCrossAxis(
          maxExtent: columnWidth,
          sliver: _StayingBox(
            covered: MediaQuery.paddingOf(context).bottom,
            child: column,
          ),
        ),
        SliverCrossAxisExpanded(flex: 1, sliver: sliver),
      ],
    ),
  );
}

/// Asks for the correction of the scroll offset that a sliver of the [group]
/// asks for, which a [SliverCrossAxisGroup] does not pass on.
class _CorrectedAsItsSlivers extends SingleChildRenderObjectWidget {
  const _CorrectedAsItsSlivers({required SliverCrossAxisGroup group})
    : super(child: group);

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderCorrectedAsItsSlivers();
}

class _RenderCorrectedAsItsSlivers extends RenderProxySliver {
  @override
  void performLayout() {
    super.performLayout();
    child!.visitChildren((sliver) {
      final correction =
          (sliver as RenderSliver).geometry!.scrollOffsetCorrection;
      if (correction != null) {
        geometry = SliverGeometry(scrollOffsetCorrection: correction);
      }
    });
  }
}

/// [child] as a sliver that stays at the top of the window, where the window is
/// high enough for it without the [covered] pixels at its bottom. The group
/// around it takes it away at its own end.
class _StayingBox extends SingleChildRenderObjectWidget {
  const _StayingBox({required this.covered, required Widget super.child});

  final double covered;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderStayingBox(covered);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) =>
      (renderObject as _RenderStayingBox).covered = covered;
}

class _RenderStayingBox extends RenderSliverSingleBoxAdapter {
  _RenderStayingBox(this._covered);

  double _covered;
  set covered(double value) {
    if (value == _covered) return;
    _covered = value;
    markNeedsLayout();
  }

  bool get _stays =>
      child!.size.height <= constraints.viewportMainAxisExtent - _covered;

  @override
  void performLayout() {
    final box = child!
      ..layout(constraints.asBoxConstraints(), parentUsesSize: true);
    final height = box.size.height;
    final room = constraints.remainingPaintExtent;
    final scrolling = calculatePaintOffset(constraints, from: 0, to: height);
    geometry = SliverGeometry(
      scrollExtent: height,
      layoutExtent: scrolling,
      paintExtent: _stays ? math.min(height, room) : scrolling,
      maxPaintExtent: height,
      cacheExtent: calculateCacheOffset(constraints, from: 0, to: height),
      hasVisualOverflow: height > room || constraints.scrollOffset > 0,
    );
    setChildParentData(box, constraints, geometry!);
  }

  @override
  void setChildParentData(
    RenderObject child,
    SliverConstraints constraints,
    SliverGeometry geometry,
  ) => (child.parentData! as SliverPhysicalParentData).paintOffset = Offset(
    0,
    childMainAxisPosition(child as RenderBox),
  );

  @override
  double childMainAxisPosition(RenderBox child) =>
      _stays ? 0 : -constraints.scrollOffset;

  /// Where the box is now, so that the focus on a button in it does not scroll
  /// the page while it stays.
  @override
  double childScrollOffset(RenderObject child) =>
      constraints.scrollOffset + childMainAxisPosition(child as RenderBox);
}
