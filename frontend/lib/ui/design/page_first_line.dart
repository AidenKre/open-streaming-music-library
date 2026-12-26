import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Between any two parts of the line.
const _gap = 8.0;

enum PageFirstLinePart { start, title, end }

/// Where the parts of a [PageFirstLine] stand.
typedef FirstLineMeasures = ({
  /// The room above each of its two lines.
  double top,

  /// The room before the title when another part stands there, besides that
  /// between any two parts. It shrinks for a title that would wrap, and for the
  /// refresh button where that would not fit.
  double indent,

  /// Where the title begins on a line of its own.
  double ownLineLeft,
});

/// The first line of a page's header: at its left what leaves the page or leads
/// the line, at its right the buttons, and the title in the room between them.
///
/// Where the longest word of the title, and the refresh button after it, do not
/// fit into that room, the title stands on a line of its own below the others.
/// Each of the two lines is at least as high as the least height that is asked
/// for.
class PageFirstLine
    extends SlottedMultiChildRenderObjectWidget<PageFirstLinePart, RenderBox> {
  const PageFirstLine({
    super.key,
    required this.measures,
    this.start = const [],
    required this.title,
    this.end = const [],
  });

  /// How wide parts of these [widths] are beside each other.
  static double widthOf(List<double> widths) =>
      widths.fold(-_gap, (sum, width) => sum + _gap + width);

  final FirstLineMeasures measures;
  final List<Widget> start;
  final Widget title;
  final List<Widget> end;

  @override
  Iterable<PageFirstLinePart> get slots => PageFirstLinePart.values;

  @override
  Widget? childForSlot(PageFirstLinePart slot) => switch (slot) {
    .start => _row(start),
    .title => title,
    .end => _row(end),
  };

  static Widget? _row(List<Widget> parts) => parts.isEmpty
      ? null
      : Row(
          mainAxisSize: .min,
          crossAxisAlignment: .start,
          spacing: _gap,
          children: parts,
        );

  @override
  RenderPageFirstLine createRenderObject(BuildContext context) =>
      RenderPageFirstLine(measures);

  @override
  void updateRenderObject(
    BuildContext context,
    RenderPageFirstLine renderObject,
  ) => renderObject.measures = measures;
}

class RenderPageFirstLine extends RenderBox
    with SlottedContainerRenderObjectMixin<PageFirstLinePart, RenderBox> {
  RenderPageFirstLine(this._measures);

  FirstLineMeasures _measures;
  set measures(FirstLineMeasures value) {
    if (value == _measures) return;
    _measures = value;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderObject child) {
    if (child.parentData is! BoxParentData) child.parentData = BoxParentData();
  }

  BoxParentData _placeOf(RenderBox child) => child.parentData! as BoxParentData;

  /// Lays out the buttons at one end of the line.
  Size _layOut(PageFirstLinePart part, double maxWidth) {
    final child = childForSlot(part);
    if (child == null) return Size.zero;
    child.layout(
      BoxConstraints(maxWidth: math.max(0, maxWidth)),
      parentUsesSize: true,
    );
    return child.size;
  }

  @override
  void performLayout() {
    final (:top, indent: _, :ownLineLeft) = _measures;
    final width = constraints.maxWidth;
    final start = _layOut(.start, width);
    final left = start.isEmpty ? 0.0 : start.width + _gap;
    final end = _layOut(.end, width - left);
    final right = end.isEmpty ? width : width - end.width - _gap;
    if (childForSlot(.start) case final child?) {
      _placeOf(child).offset = Offset(0, top);
    }
    if (childForSlot(.end) case final child?) {
      _placeOf(child).offset = Offset(width - end.width, top);
    }

    final title = childForSlot(.title)!;
    final buttonsHeight = math.max(start.height, end.height);
    final isAlone = start.isEmpty && end.isEmpty;
    final fits =
        isAlone || title.getMinIntrinsicWidth(double.infinity) <= right - left;
    final firstHeight = _heightOf(buttonsHeight);
    final place = fits
        ? Offset(left + _indentIn(right - left), top)
        : Offset(ownLineLeft, firstHeight + top);
    title.layout(
      BoxConstraints.tightFor(
        width: math.max(0, (fits ? right : width) - place.dx),
      ),
      parentUsesSize: true,
    );
    _placeOf(title).offset = place;
    size = constraints.constrain(
      Size(
        width,
        fits
            ? math.max(firstHeight, _heightOf(title.size.height))
            : firstHeight + _heightOf(title.size.height),
      ),
    );
  }

  /// The height of a line with parts that are [parts] high.
  double _heightOf(double parts) =>
      math.max(constraints.minHeight, _measures.top + parts);

  /// The room before the title where there are [room] pixels for both.
  double _indentIn(double room) {
    if (_measures.indent == 0) return 0;
    final title = childForSlot(.title)!;
    final needed = math.max(
      title.getMinIntrinsicWidth(double.infinity),
      title.getMaxIntrinsicWidth(double.infinity),
    );
    return clampDouble(room - needed, 0, _measures.indent);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    for (final child in children) {
      context.paintChild(child, offset + _placeOf(child).offset);
    }
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      children.any(
        (child) => result.addWithPaintOffset(
          offset: _placeOf(child).offset,
          position: position,
          hitTest: (result, position) =>
              child.hitTest(result, position: position),
        ),
      );
}
