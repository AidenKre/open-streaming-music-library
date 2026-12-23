import 'package:flutter/rendering.dart';

/// What draws something, and is painted while [act] runs; each part as often as
/// it is painted. Those that only hold others are left out.
Future<List<RenderObject>> partsPaintedDuring(
  Future<void> Function() act,
) async {
  final painted = <RenderObject>[];
  debugOnProfilePaint = (object) {
    // A layer that is only put in its place again is announced too.
    if (object.isRepaintBoundary && !object.debugNeedsPaint) return;
    if (_draws(object)) painted.add(object);
  };
  try {
    await act();
  } finally {
    debugOnProfilePaint = null;
  }
  return painted;
}

/// Whether [object] is the last of its branch, so that it draws and does not
/// only hold others.
bool _draws(RenderObject object) {
  var hasChild = false;
  object.visitChildren((_) => hasChild = true);
  return !hasChild;
}

/// Whether [object] is [root] or somewhere below it.
bool isWithin(RenderObject object, RenderObject root) {
  for (RenderObject? at = object; at != null; at = at.parent) {
    if (identical(at, root)) return true;
  }
  return false;
}
