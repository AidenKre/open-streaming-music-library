import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Before the toner patch.
const _gap = 8.0;

/// Between the title and the refresh button. The second print of a large title
/// smears into it.
const _beforeRefresh = 12.0;

/// From the title to the part beside it: room for the refresh button, which is
/// kept also where there is none, so that nothing moves for it.
const _beforeBeside = 62.0;

/// A narrower patch would be a few single marks.
const _leastPatch = 24.0;

enum PageTitleLinePart { title, refresh, beside, patch }

/// Where the parts of a [PageTitleLine] stand. Vertical places are from its
/// top.
typedef TitleLineMeasures = ({
  /// The height without a title that wraps. The refresh button and what stands
  /// beside the title are in the middle of it.
  double height,
  double titleTop,

  /// The room before the title. It shrinks for a title that would wrap.
  double indent,
  PatchPlace patch,
});

/// Where a toner patch stands, at the right end of the room that is left.
typedef PatchPlace = ({
  /// Its size, where there is room for that.
  Size size,
  double top,

  /// How far from the end of the room it stands, where there is more room.
  double inset,

  /// How far past the right edge of the line the room goes on.
  double reach,
});

/// The title of a page, right after it the refresh button, then the part beside
/// it and, in the room that is left, the toner patch. Each of them is optional.
///
/// It is as wide as the room it is given. A title that is too long for all of
/// them wraps.
class PageTitleLine
    extends SlottedMultiChildRenderObjectWidget<PageTitleLinePart, RenderBox> {
  const PageTitleLine({super.key, required this.measures, required this.parts});

  final TitleLineMeasures measures;
  final Map<PageTitleLinePart, Widget> parts;

  @override
  Iterable<PageTitleLinePart> get slots => PageTitleLinePart.values;

  @override
  Widget? childForSlot(PageTitleLinePart slot) => parts[slot];

  @override
  RenderPageTitleLine createRenderObject(BuildContext context) =>
      RenderPageTitleLine(measures);

  @override
  void updateRenderObject(
    BuildContext context,
    RenderPageTitleLine renderObject,
  ) => renderObject.measures = measures;
}

class RenderPageTitleLine extends RenderBox
    with SlottedContainerRenderObjectMixin<PageTitleLinePart, RenderBox> {
  RenderPageTitleLine(this._measures);

  TitleLineMeasures _measures;
  set measures(TitleLineMeasures value) {
    if (value == _measures) return;
    _measures = value;
    markNeedsLayout();
  }

  /// Whether there is enough room for the patch.
  bool _showsPatch = false;

  @override
  void setupParentData(RenderObject child) {
    if (child.parentData is! BoxParentData) child.parentData = BoxParentData();
  }

  void _put(RenderBox child, double left, double top) =>
      (child.parentData! as BoxParentData).offset = Offset(left, top);

  Size _layOut(PageTitleLinePart part, double maxWidth) {
    final child = childForSlot(part);
    if (child == null) return Size.zero;
    child.layout(BoxConstraints(maxWidth: maxWidth), parentUsesSize: true);
    return child.size;
  }

  @override
  void performLayout() {
    final width = constraints.maxWidth;
    final middle = _measures.height / 2;
    final refresh = _layOut(.refresh, width);
    final beside = _layOut(.beside, width);

    var end = 0.0;
    var bottom = _measures.height;
    if (childForSlot(.title) case final title?) {
      final afterTitle = math.max(
        beside.isEmpty ? 0.0 : _beforeBeside + beside.width,
        refresh.isEmpty ? 0.0 : _beforeRefresh + refresh.width,
      );
      final indent = _indentOf(title, width: width);
      final titleSize = _layOut(
        .title,
        math.max(0, width - indent - afterTitle),
      );
      _put(title, indent, _measures.titleTop);
      end = indent + titleSize.width;
      bottom = math.max(bottom, _measures.titleTop + titleSize.height);
    }
    if (childForSlot(.beside) case final child?) {
      final left = end == 0 ? 0.0 : end + _beforeBeside;
      // Its first line is as high as a button; what is below hangs over.
      _put(child, left, middle - 24);
      bottom = math.max(bottom, middle - 24 + beside.height);
    }
    if (childForSlot(.refresh) case final child?) {
      _put(child, end + _beforeRefresh, middle - refresh.height / 2);
      end += _beforeRefresh + refresh.width;
    }
    if (childForSlot(.beside) case final child?) {
      end = (child.parentData! as BoxParentData).offset.dx + beside.width;
    }
    _layOutPatch(from: end + _gap, to: width + _measures.patch.reach);
    size = constraints.constrain(Size(width, bottom));
  }

  /// The room before [title], less where it would have to wrap for that. The
  /// refresh button does not count, for no part moves because of it.
  double _indentOf(RenderBox title, {required double width}) => clampDouble(
    width - title.getMaxIntrinsicWidth(double.infinity),
    0,
    _measures.indent,
  );

  void _layOutPatch({required double from, required double to}) {
    final patch = childForSlot(.patch);
    if (patch == null) return;
    final (:size, :top, :inset, reach: _) = _measures.patch;
    final room = math.max(0.0, to - from);
    final width = math.min(size.width, room);
    _showsPatch = width >= _leastPatch;
    patch.layout(BoxConstraints.tightFor(width: width, height: size.height));
    _put(patch, to - math.min(inset, room - width) - width, top);
  }

  Iterable<RenderBox> get _shownChildren => [
    for (final part in PageTitleLinePart.values)
      if (part != .patch || _showsPatch) ?childForSlot(part),
  ];

  @override
  void paint(PaintingContext context, Offset offset) {
    for (final child in _shownChildren.toList().reversed) {
      final place = (child.parentData! as BoxParentData).offset;
      context.paintChild(child, offset + place);
    }
  }

  @override
  bool paintsChild(RenderObject child) => _shownChildren.contains(child);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      _shownChildren.any(
        (child) => result.addWithPaintOffset(
          offset: (child.parentData! as BoxParentData).offset,
          position: position,
          hitTest: (result, position) =>
              child.hitTest(result, position: position),
        ),
      );
}
