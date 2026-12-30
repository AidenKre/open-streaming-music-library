import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// The box [child] as a sliver above a list. The list stays where it is when
/// the [child] gets another height while all of it is scrolled out of sight.
class HeadAboveList extends SingleChildRenderObjectWidget {
  const HeadAboveList({super.key, required Widget super.child});

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderHeadAboveList();
}

class _RenderHeadAboveList extends RenderSliverToBoxAdapter {
  /// Null before the first layout.
  double? _height;

  @override
  void performLayout() {
    super.performLayout();
    final before = _height;
    final height = _height = child!.size.height;
    if (before == null || height == before) return;
    if (constraints.scrollOffset < before) return;
    geometry = SliverGeometry(scrollOffsetCorrection: height - before);
  }
}
