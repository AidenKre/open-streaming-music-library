import 'dart:math' as math;

import 'package:flutter/widgets.dart';

/// Puts a small part over the page where it wants to stand, but always inside
/// [margins] of the window.
abstract class InsideWindow extends SingleChildLayoutDelegate {
  const InsideWindow({required this.margins});

  final EdgeInsets margins;

  /// Where a part of a [size] should stand in the [room] there is.
  Offset wantedIn(Rect room, Size size);

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      constraints.loosen().deflate(margins);

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final room = margins.deflateRect(Offset.zero & size);
    final wanted = wantedIn(room, childSize);
    return Offset(
      math.max(room.left, math.min(wanted.dx, room.right - childSize.width)),
      math.max(room.top, math.min(wanted.dy, room.bottom - childSize.height)),
    );
  }
}
