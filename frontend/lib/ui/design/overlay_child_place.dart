import 'package:flutter/widgets.dart';

extension OverlayChildPlace on OverlayChildLayoutInfo {
  /// Where the child of the [OverlayPortal] stands in the [Overlay].
  Rect get childRect =>
      MatrixUtils.transformRect(childPaintTransform, Offset.zero & childSize);
}
