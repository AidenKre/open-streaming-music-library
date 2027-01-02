import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'page_scroll.dart';
import 'page_spec.dart';

/// The parts of the head of a page. The first three are the header, from top to
/// bottom.
enum PageHeadPart {
  above,

  /// What of the header stays at the top when the rest scrolls away.
  staying,
  below,

  /// What is shown at the top, over [staying], while the rest is scrolled away.
  slim,
}

/// The first sliver of a page: its header and its slim head. It has no ground;
/// the `BelowPageHead` after it keeps the rest of the page from showing
/// through.
class PageHead
    extends SlottedMultiChildRenderObjectWidget<PageHeadPart, RenderBox> {
  const PageHead({
    super.key,
    required this.padding,
    required this.extents,
    required this.hasOwnEnd,
    required this.slimReplacesStaying,
    required this.parts,
  });

  /// The room above the head.
  final double padding;

  /// Is told how high the head is, in each layout.
  final PageHeadExtents extents;

  /// Whether the header ends with [PageSpec.headerEnd].
  final bool hasOwnEnd;

  /// Whether the slim head takes the place of [PageHeadPart.staying] and does
  /// not stand above it.
  final bool slimReplacesStaying;

  final Map<PageHeadPart, Widget> parts;

  @override
  Iterable<PageHeadPart> get slots => PageHeadPart.values;

  @override
  Widget? childForSlot(PageHeadPart slot) => parts[slot];

  @override
  RenderPageHead createRenderObject(BuildContext context) => RenderPageHead(
    padding,
    extents,
    hasOwnEnd: hasOwnEnd,
    slimReplacesStaying: slimReplacesStaying,
  );

  @override
  void updateRenderObject(BuildContext context, RenderPageHead renderObject) =>
      renderObject
        ..padding = padding
        ..extents = extents
        ..hasOwnEnd = hasOwnEnd
        ..slimReplacesStaying = slimReplacesStaying;
}

class RenderPageHead extends RenderSliver
    with
        SlottedContainerRenderObjectMixin<PageHeadPart, RenderBox>,
        RenderSliverHelpers {
  RenderPageHead(
    this._padding,
    this._extents, {
    required bool hasOwnEnd,
    required bool slimReplacesStaying,
  }) : _hasOwnEnd = hasOwnEnd,
       _slimReplacesStaying = slimReplacesStaying;

  double _padding;
  set padding(double value) {
    if (value == _padding) return;
    _padding = value;
    markNeedsLayout();
  }

  PageHeadExtents _extents;
  set extents(PageHeadExtents value) {
    if (value == _extents) return;
    _extents = value;
    markNeedsLayout();
  }

  bool _hasOwnEnd;
  set hasOwnEnd(bool value) {
    if (value == _hasOwnEnd) return;
    _hasOwnEnd = value;
    markNeedsLayout();
  }

  bool _slimReplacesStaying;
  set slimReplacesStaying(bool value) {
    if (value == _slimReplacesStaying) return;
    _slimReplacesStaying = value;
    markNeedsLayout();
  }

  bool _isSlim = false;

  /// The parts to be seen at this scroll offset, the uppermost layer first.
  List<PageHeadPart> get _shownParts => switch (_isSlim) {
    true when _slimReplacesStaying => const [.slim],
    true => const [.slim, .staying],
    false => const [.staying, .above, .below],
  };

  @override
  void setupParentData(RenderObject child) {
    if (child.parentData is! SliverPhysicalParentData) {
      child.parentData = SliverPhysicalParentData();
    }
  }

  SliverPhysicalParentData _placeOf(RenderBox child) =>
      child.parentData! as SliverPhysicalParentData;

  double _layOut(PageHeadPart part) {
    final child = childForSlot(part);
    if (child == null) return 0;
    child.layout(
      BoxConstraints.tightFor(width: constraints.crossAxisExtent),
      parentUsesSize: true,
    );
    return child.size.height;
  }

  void _put(PageHeadPart part, double top) {
    if (childForSlot(part) case final child?) {
      _placeOf(child).paintOffset = Offset(0, top);
    }
  }

  @override
  void performLayout() {
    final stayingTop = _padding + _layOut(.above);
    final stayingHeight = _layOut(.staying);
    final belowTop = stayingTop + stayingHeight;
    final header = belowTop + _layOut(.below);
    final slimHeight = _layOut(.slim);
    final staying = childForSlot(.staying) == null
        ? 0.0
        : _padding + stayingHeight;
    final withSlimHead =
        _padding + slimHeight + (_slimReplacesStaying ? 0 : stayingHeight);
    final offset = constraints.scrollOffset;
    // A header that changes out of sight must not move the list.
    final isOutOfSight = _hasOwnEnd && _extents.isSlimAt(offset);
    final growth = isOutOfSight ? header - _extents.header : 0.0;
    _extents
      ..header = header
      ..staying = staying
      ..hasOwnEnd = _hasOwnEnd
      ..withSlimHead = childForSlot(.slim) == null ? null : withSlimHead;

    if (growth != 0) {
      geometry = SliverGeometry(scrollOffsetCorrection: growth);
      return;
    }

    _isSlim = _extents.isSlimAt(offset);
    _put(.above, _padding - offset);
    _put(
      .staying,
      _isSlim ? _padding + slimHeight : math.max(_padding, stayingTop - offset),
    );
    _put(.below, belowTop - offset);
    _put(.slim, _padding);

    final stays = _isSlim ? withSlimHead : staying;
    final room = constraints.remainingPaintExtent;
    final scrolling = clampDouble(header - offset, 0, room);
    geometry = SliverGeometry(
      scrollExtent: header,
      layoutExtent: scrolling,
      paintExtent: math.min(room, math.max(scrolling, stays)),
      maxPaintExtent: math.max(header, stays),
      cacheExtent: calculateCacheOffset(constraints, from: 0, to: header),
      hasVisualOverflow: offset > 0 || header > room,
    );
  }

  /// The room below the part that stays, for what scrolls away under it; null
  /// where nothing stays.
  Rect? get _belowStaying => switch (childForSlot(.staying)) {
    null => null,
    final child => Rect.fromLTRB(
      0,
      childMainAxisPosition(child) + child.size.height,
      constraints.crossAxisExtent,
      math.max(constraints.viewportMainAxisExtent, geometry!.paintExtent),
    ),
  };

  final _belowLayer = LayerHandle<ClipRectLayer>();

  @override
  void paint(PaintingContext context, Offset offset) {
    if (!geometry!.visible) return;
    ClipRectLayer? belowLayer;
    for (final part in _shownParts.reversed) {
      final child = childForSlot(part);
      if (child == null) continue;
      void paintPart(PaintingContext context, Offset offset) =>
          context.paintChild(child, offset + _placeOf(child).paintOffset);
      if (part == .below) {
        if (_belowStaying case final room?) {
          belowLayer = context.pushClipRect(
            needsCompositing,
            offset,
            room,
            paintPart,
            oldLayer: _belowLayer.layer,
          );
          continue;
        }
      }
      paintPart(context, offset);
    }
    _belowLayer.layer = belowLayer;
  }

  @override
  void dispose() {
    _belowLayer.layer = null;
    super.dispose();
  }

  @override
  Rect? describeApproximatePaintClip(RenderObject child) =>
      child == childForSlot(.below) ? _belowStaying : null;

  @override
  bool paintsChild(RenderObject child) =>
      _shownParts.any((part) => childForSlot(part) == child);

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) {
    // The header and the slim head both have Back and Select, to be read once.
    for (final part in _shownParts) {
      if (childForSlot(part) case final child?) visitor(child);
    }
  }

  @override
  bool hitTestChildren(
    SliverHitTestResult result, {
    required double mainAxisPosition,
    required double crossAxisPosition,
  }) {
    final boxResult = BoxHitTestResult.wrap(result);
    for (final part in _shownParts) {
      final child = childForSlot(part);
      if (child == null) continue;
      final isCovered =
          part == .below && mainAxisPosition < (_belowStaying?.top ?? 0);
      if (!isCovered &&
          hitTestBoxChild(
            boxResult,
            child,
            mainAxisPosition: mainAxisPosition,
            crossAxisPosition: crossAxisPosition,
          )) {
        return true;
      }
    }
    return false;
  }

  @override
  double childMainAxisPosition(RenderBox child) =>
      _placeOf(child).paintOffset.dy;

  /// For a part that stays this is where it is now, so that the focus on a
  /// button in it does not scroll the page. The rest of the header would still
  /// be behind the slim head if the focus only brought it to the top.
  @override
  double childScrollOffset(RenderObject child) {
    final offset =
        constraints.scrollOffset + childMainAxisPosition(child as RenderBox);
    return _isSlim && !paintsChild(child)
        ? offset - _extents.withSlimHead!
        : offset;
  }

  @override
  void applyPaintTransform(RenderObject child, Matrix4 transform) =>
      applyPaintTransformForBoxChild(child as RenderBox, transform);
}
