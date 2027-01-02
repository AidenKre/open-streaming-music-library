import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'button.dart';
import 'page_head_line.dart';

// The measures here are from the approved drawing: see tokens.dart.

/// Before the toner patch and before the search.
const _gap = 8.0;

/// Between the title and the refresh button. The second print of a large title
/// smears into it.
const _beforeRefresh = 12.0;

/// From the title to the tabs: room for the refresh button, which is kept also
/// where there is none, so that nothing moves for it.
const _beforeTabs = 62.0;

/// Where the line below the tabs begins, from their top left corner: under
/// their first word, as far down as they are high.
final _tabsLinePlace = Offset(12, Button.leastSize.height);

/// How much of the height of that line counts as its own. The rest of it
/// reaches into the next line of the page.
const _tabsLineRoom = 0.73;

/// A narrower patch would be a few single marks.
const _leastPatch = 24.0;

enum PageTitleLinePart { title, refresh, tabs, tabsLine, search, patch }

/// Where the parts of a [PageTitleLine] stand. Vertical places are from its
/// top.
typedef TitleLineMeasures = ({
  /// The height without a title that wraps. The refresh button, the search and
  /// tabs beside the title are in the middle of it.
  double height,
  double titleTop,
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

/// The title of a page, right after it the refresh button, then the tabs with
/// the line below them, the toner patch in the room that is left, and at the
/// right end the search. Each of them is optional.
///
/// It is as wide as the room it is given. Where the whole title, the tabs and
/// the search do not fit beside each other, the tabs go below the title. A
/// title that is too long also then wraps between its words, and one word that
/// is too long breaks.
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

  BoxParentData _placeOf(RenderBox child) => child.parentData! as BoxParentData;

  void _put(RenderBox child, double left, double top) =>
      _placeOf(child).offset = Offset(left, top);

  Size _layOut(PageTitleLinePart part, double maxWidth) {
    final child = childForSlot(part);
    if (child == null) return Size.zero;
    child.layout(BoxConstraints(maxWidth: maxWidth), parentUsesSize: true);
    return child.size;
  }

  /// The title at the width of its longest word, and the refresh button. The
  /// other parts do not count.
  @override
  double computeMinIntrinsicWidth(double height) {
    final title = childForSlot(.title)?.getMinIntrinsicWidth(height) ?? 0;
    final refresh = childForSlot(.refresh);
    return refresh == null
        ? title
        : title + _beforeRefresh + refresh.getMinIntrinsicWidth(height);
  }

  /// The whole title. The refresh button does not count, for no part moves
  /// because of it.
  @override
  double computeMaxIntrinsicWidth(double height) =>
      childForSlot(.title)?.getMaxIntrinsicWidth(height) ?? 0;

  @override
  void performLayout() {
    final width = constraints.maxWidth;
    final top = (_measures.height - headLineRoom.minHeight) / 2;
    final tabs = _layOut(.tabs, width);
    final line = _layOut(.tabsLine, math.max(0, width - _tabsLinePlace.dx));
    final search = _layOut(.search, width);
    final end = search.isEmpty ? width : width - search.width - _gap;
    if (childForSlot(.search) case final child?) {
      _put(child, width - search.width, top);
    }

    final title = childForSlot(.title);
    final besideTitle = title == null
        ? 0.0
        : title.getMaxIntrinsicWidth(double.infinity) + _beforeTabs;
    // A search that is not higher than the tabs has room for their line below.
    final lineEnd = search.height <= _tabsLinePlace.dy ? width : end;
    final tabsAreBeside =
        besideTitle + tabs.width <= end &&
        besideTitle + _tabsLinePlace.dx + line.width <= lineEnd;

    final titleArea = _layOutTitle(
      end: end,
      beforeEnd: tabs.isEmpty || !tabsAreBeside ? 0 : _beforeTabs + tabs.width,
    );
    var bottom = math.max(_measures.height, titleArea.bottom);
    if (!search.isEmpty) bottom = math.max(bottom, top + search.height);

    var patchStart = titleArea.right;
    if (childForSlot(.tabs) case final child?) {
      final place = tabsAreBeside
          ? Offset(besideTitle, top)
          : Offset(0, bottom);
      _put(child, place.dx, place.dy);
      if (tabsAreBeside) patchStart = place.dx + tabs.width;
      bottom = math.max(bottom, place.dy + tabs.height);
      if (childForSlot(.tabsLine) case final child?) {
        final at = place + _tabsLinePlace;
        _put(child, at.dx, at.dy);
        bottom = math.max(bottom, at.dy + line.height * _tabsLineRoom);
      }
    }
    _layOutPatch(from: patchStart + _gap, to: end + _measures.patch.reach);
    size = constraints.constrain(Size(width, bottom));
  }

  /// Lays out the title and the refresh button, with [beforeEnd] left free
  /// before [end], and returns the room they take.
  Rect _layOutTitle({required double end, required double beforeEnd}) {
    final refresh = _layOut(.refresh, constraints.maxWidth);
    var area = Rect.zero;
    if (childForSlot(.title) case final title?) {
      final afterTitle = math.max(
        beforeEnd,
        refresh.isEmpty ? 0.0 : _beforeRefresh + refresh.width,
      );
      final room = math.max(0.0, end - afterTitle);
      final longestWord = title.getMinIntrinsicWidth(double.infinity);
      // The room is a sum, which may be a rounding error too narrow for a word
      // that just fits.
      final isWordCut = longestWord > room + precisionErrorTolerance;
      final titleSize = _layOut(
        .title,
        isWordCut ? room : math.max(longestWord, room),
      );
      _put(title, 0, _measures.titleTop);
      area = _placeOf(title).offset & titleSize;
    }
    if (childForSlot(.refresh) case final child?) {
      final left = area.right + _beforeRefresh;
      _put(child, left, (_measures.height - refresh.height) / 2);
      area = Rect.fromLTRB(
        area.left,
        area.top,
        left + refresh.width,
        area.bottom,
      );
    }
    return area;
  }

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
      context.paintChild(child, offset + _placeOf(child).offset);
    }
  }

  @override
  bool paintsChild(RenderObject child) => _shownChildren.contains(child);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      _shownChildren.any(
        (child) => result.addWithPaintOffset(
          offset: _placeOf(child).offset,
          position: position,
          hitTest: (result, position) =>
              child.hitTest(result, position: position),
        ),
      );
}
