import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// What draws something, and is painted while [act] runs; each part as often as
/// it is painted. Those that hold others and have no painter are left out, or
/// with [holdersToo] are listed as well: some of them draw by themselves.
Future<List<RenderObject>> partsPaintedDuring(
  Future<void> Function() act, {
  bool holdersToo = false,
}) async {
  final painted = <RenderObject>[];
  debugOnProfilePaint = (object) {
    // A layer that is only put in its place again is announced too.
    if (object.isRepaintBoundary && !object.debugNeedsPaint) return;
    if (holdersToo || _draws(object)) painted.add(object);
  };
  try {
    await act();
  } finally {
    debugOnProfilePaint = null;
  }
  return painted;
}

/// How often what draws something in one of [places] is painted while [act]
/// runs. The places are looked for when it has ended.
Future<int> paintsDuring(
  WidgetTester tester,
  Finder places,
  Future<void> Function() act,
) async {
  final painted = await partsPaintedDuring(act);
  final roots = tester.renderObjectList(places).toList();
  return painted
      .where((part) => roots.any((root) => isWithin(part, root)))
      .length;
}

/// The widgets that are built while [act] runs, each as often as it is built.
/// Only those whose element passes [where], which is asked at the build: later
/// the element may be gone.
Future<List<Widget>> widgetsBuiltDuring(
  Future<void> Function() act, {
  required bool Function(Element element) where,
}) async {
  final built = <Widget>[];
  debugOnRebuildDirtyWidget = (element, _) {
    if (where(element)) built.add(element.widget);
  };
  try {
    await act();
  } finally {
    debugOnRebuildDirtyWidget = null;
  }
  return built;
}

/// Whether [object] draws and does not only hold others: it has a painter, or
/// it is the last of its branch.
bool _draws(RenderObject object) {
  if (object case RenderCustomPaint(
    :final painter,
    :final foregroundPainter,
  ) when (painter ?? foregroundPainter) != null) {
    return true;
  }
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
