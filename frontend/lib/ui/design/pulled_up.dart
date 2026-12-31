import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// [child], drawn [by] pixels above its place and with as much less room, for
/// letters that have empty room of their own above or below them.
///
/// What reaches out of its place takes no press.
class PulledUp extends SingleChildRenderObjectWidget {
  const PulledUp({super.key, required this.by, required Widget super.child});

  final double by;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderPulledUp(by);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) =>
      (renderObject as _RenderPulledUp).by = by;
}

class _RenderPulledUp extends RenderShiftedBox {
  _RenderPulledUp(this._by) : super(null);

  double _by;
  set by(double value) {
    if (value == _by) return;
    _by = value;
    markNeedsLayout();
  }

  @override
  void performLayout() {
    final box = child!..layout(constraints, parentUsesSize: true);
    (box.parentData! as BoxParentData).offset = Offset(0, -_by);
    size = constraints.constrain(
      Size(box.size.width, math.max(0, box.size.height - _by)),
    );
  }
}
