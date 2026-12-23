import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/shrinking_sides.dart';

/// How high a button is whose label stands in one line.
const selectBarButtonHeight = 44.0;

/// How wide [button] likes to be.
double _widthOf(RenderBox button) =>
    button.getMaxIntrinsicWidth(double.infinity);

/// Makes [button] as wide as [width], and higher only where its label breaks.
void _layOut(RenderBox button, double width) => button.layout(
  BoxConstraints(
    minWidth: width,
    maxWidth: width,
    minHeight: selectBarButtonHeight,
    maxHeight: leastUnbrokenWidthOf(button) > width
        ? double.infinity
        : selectBarButtonHeight,
  ),
  parentUsesSize: true,
);

/// The buttons of [actions] in lines over the whole width it is given. Those of
/// a line share it equally, and one that would have to break its label there
/// begins the next line. The [menu] stands at the end of the last line, as wide
/// as it is high.
///
/// The design's `ButtonLines` is the one that stacks: there all buttons stand
/// in one line or each on its own, the last one on top.
class WrappingButtonLines extends MultiChildRenderObjectWidget {
  WrappingButtonLines({super.key, required List<Widget> actions, Widget? menu})
    : _hasMenu = menu != null,
      super(children: [...actions, ?menu]);

  final bool _hasMenu;

  /// Between two buttons and between two lines.
  static const gap = 10.0;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderWrappingButtonLines(hasMenu: _hasMenu);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) =>
      (renderObject as _RenderWrappingButtonLines).hasMenu = _hasMenu;
}

class _ButtonPlace extends ContainerBoxParentData<RenderBox> {}

class _RenderWrappingButtonLines extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _ButtonPlace>,
        RenderBoxContainerDefaultsMixin<RenderBox, _ButtonPlace> {
  _RenderWrappingButtonLines({required bool hasMenu}) : _hasMenu = hasMenu;

  static const _gap = WrappingButtonLines.gap;

  bool _hasMenu;
  set hasMenu(bool value) {
    if (value == _hasMenu) return;
    _hasMenu = value;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _ButtonPlace) child.parentData = _ButtonPlace();
  }

  /// How wide each of [count] buttons in a line of [width] is.
  static double _shareOf(double width, int count) =>
      (width - _gap * (count - 1)) / count;

  @override
  void performLayout() {
    final width = constraints.maxWidth;
    final actions = getChildrenAsList();
    final menu = _hasMenu ? actions.removeLast() : null;
    final lastWidth = menu == null
        ? width
        : width - _gap - selectBarButtonHeight;

    final lines = _linesOf(actions, width: width, lastWidth: lastWidth);
    var top = 0.0;
    for (final line in lines) {
      final isLast = line == lines.last;
      final share = _shareOf(isLast ? lastWidth : width, line.length);
      var height = selectBarButtonHeight;
      for (final (index, button) in line.indexed) {
        _layOut(button, share);
        height = math.max(height, button.size.height);
        _put(button, Offset(index * (share + _gap), top));
      }
      if (isLast && menu != null) {
        menu.layout(
          BoxConstraints.tight(const Size.square(selectBarButtonHeight)),
        );
        _put(menu, Offset(width - selectBarButtonHeight, top));
      }
      top += height + _gap;
    }
    size = constraints.constrain(Size(width, top - _gap));
  }

  /// [actions] in lines of [width], the last one of which is [lastWidth] wide.
  static List<List<RenderBox>> _linesOf(
    List<RenderBox> actions, {
    required double width,
    required double lastWidth,
  }) {
    final lines = [<RenderBox>[]];
    var widest = 0.0;
    for (final action in actions) {
      final needed = leastUnbrokenWidthOf(action);
      final room = action == actions.last ? lastWidth : width;
      final share = _shareOf(room, lines.last.length + 1);
      if (lines.last.isNotEmpty && math.max(widest, needed) > share) {
        lines.add([]);
        widest = 0;
      }
      lines.last.add(action);
      widest = math.max(widest, needed);
    }
    return lines;
  }

  void _put(RenderBox button, Offset at) =>
      (button.parentData! as _ButtonPlace).offset = at;

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);
}

/// Gives a button more room beside its label than it likes to have, and a short
/// one as much as the others, as far as there is room.
class RoomyButton extends SingleChildRenderObjectWidget {
  const RoomyButton({super.key, required Widget super.child});

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderRoomyButton();
}

class _RenderRoomyButton extends RenderProxyBox {
  static const _extraWidth = 32.5;
  static const _leastWidth = 132.0;

  @override
  void performLayout() {
    final button = child!;
    final width = math.max(_leastWidth, _widthOf(button) + _extraWidth);
    _layOut(button, constraints.constrainWidth(width));
    size = button.size;
  }
}
