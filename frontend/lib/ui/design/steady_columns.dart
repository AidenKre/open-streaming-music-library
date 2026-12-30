import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// The [slivers] beside each other, as a [SliverCrossAxisGroup] has them, for
/// lists whose rows differ in height.
///
/// Such a list asks for a correction of the scroll offset when the rows that
/// come back above the window are higher or lower than it took them to be. The
/// group alone does not pass that on: for a frame the list is gone, and the
/// page can jump.
class SteadyColumns extends SingleChildRenderObjectWidget {
  SteadyColumns({super.key, required List<Widget> slivers})
    : super(child: SliverCrossAxisGroup(slivers: slivers));

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderSteadyColumns();
}

class _RenderSteadyColumns extends RenderProxySliver {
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
