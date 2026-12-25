import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// The [children] below each other, each as wide as the column. The foot of
/// each reaches into the next one by its entry of [overlaps], for a part that
/// has empty room of its own at its top. The last one reaches into nothing.
///
/// Where two lie over each other the upper one takes the press and the pointer.
class OverlappingColumn extends MultiChildRenderObjectWidget {
  const OverlappingColumn({
    super.key,
    required this.overlaps,
    required super.children,
  }) : assert(overlaps.length == children.length, 'one for each child');

  final List<double> overlaps;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderOverlappingColumn(overlaps);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) =>
      (renderObject as _RenderOverlappingColumn).overlaps = overlaps;
}

class _Place extends ContainerBoxParentData<RenderBox> {}

class _RenderOverlappingColumn extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _Place>,
        RenderBoxContainerDefaultsMixin<RenderBox, _Place> {
  _RenderOverlappingColumn(this._overlaps);

  List<double> _overlaps;
  set overlaps(List<double> value) {
    if (listEquals(value, _overlaps)) return;
    _overlaps = value;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _Place) child.parentData = _Place();
  }

  static _Place _placeOf(RenderBox child) => child.parentData! as _Place;

  @override
  void performLayout() {
    final width = constraints.maxWidth;
    var top = 0.0;
    var foot = 0.0;
    for (final (index, child) in getChildrenAsList().indexed) {
      child.layout(BoxConstraints.tightFor(width: width), parentUsesSize: true);
      _placeOf(child).offset = Offset(0, top);
      foot = top + child.size.height;
      top = foot - _overlaps[index];
    }
    size = constraints.constrain(Size(width, foot));
  }

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      getChildrenAsList().any(
        (child) => result.addWithPaintOffset(
          offset: _placeOf(child).offset,
          position: position,
          hitTest: (result, position) =>
              child.hitTest(result, position: position),
        ),
      );
}
