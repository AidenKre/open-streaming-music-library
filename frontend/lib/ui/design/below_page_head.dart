import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// How much of [sliver] lies behind what the slivers before it keep at the top.
double _coveredOf(RenderSliver sliver) =>
    math.max(0, sliver.constraints.overlap);

/// The [slivers] of a page after its `PageHead`. Where they lie behind what
/// stays of that they are not drawn and take no press, for it has no ground.
class BelowPageHead extends SingleChildRenderObjectWidget {
  BelowPageHead({super.key, required List<Widget> slivers})
    : super(child: SliverMainAxisGroup(slivers: slivers));

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderBelowPageHead();
}

class _RenderBelowPageHead extends RenderProxySliver {
  final _clipLayer = LayerHandle<ClipRectLayer>();

  Rect get _inSight => Rect.fromLTRB(
    0,
    _coveredOf(this),
    constraints.crossAxisExtent,
    math.max(constraints.viewportMainAxisExtent, geometry!.paintExtent),
  );

  @override
  void paint(PaintingContext context, Offset offset) {
    if (_coveredOf(this) > 0) {
      _clipLayer.layer = context.pushClipRect(
        needsCompositing,
        offset,
        _inSight,
        super.paint,
        oldLayer: _clipLayer.layer,
      );
    } else {
      _clipLayer.layer = null;
      super.paint(context, offset);
    }
  }

  @override
  void dispose() {
    _clipLayer.layer = null;
    super.dispose();
  }

  @override
  Rect? describeApproximatePaintClip(RenderObject child) =>
      _coveredOf(this) > 0 ? _inSight : null;

  @override
  bool hitTestChildren(
    SliverHitTestResult result, {
    required double mainAxisPosition,
    required double crossAxisPosition,
  }) =>
      mainAxisPosition >= _coveredOf(this) &&
      super.hitTestChildren(
        result,
        mainAxisPosition: mainAxisPosition,
        crossAxisPosition: crossAxisPosition,
      );
}

/// Stands between a `PageHead` and the [BelowPageHead], where it takes no room.
/// A row that gets the focus is scrolled to below what stays of the head.
///
/// The head cannot say itself how much it covers: the viewport would then never
/// scroll back to the focus on a button in its header.
class PageHeadCover extends LeafRenderObjectWidget {
  const PageHeadCover({super.key});

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderPageHeadCover();
}

class _RenderPageHeadCover extends RenderSliver {
  @override
  void performLayout() =>
      geometry = SliverGeometry(maxScrollObstructionExtent: _coveredOf(this));
}
