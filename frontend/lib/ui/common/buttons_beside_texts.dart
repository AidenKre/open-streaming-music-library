import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// The distances of a [ButtonsBesideTexts].
typedef ButtonsPlace = ({
  /// The least width of the texts beside the buttons.
  double leastTexts,

  /// Between the texts and the buttons beside them.
  double gap,

  /// How far the texts stay from the right end without buttons beside them.
  double textsEnd,

  /// Below the texts, where no buttons are under them.
  double belowTexts,

  /// Whether buttons beside the texts stand in the middle of the height, and
  /// not at the top.
  bool isInMiddle,
});

/// The [texts] of a row with its [buttons] at the right end, 8 pixels apart.
/// Where that leaves the texts too little room, the buttons stand under them,
/// from the left on and in as many lines as they need.
///
/// It is as wide as the room it is given and at least 50 pixels high. A button
/// is 44 pixels high, and higher where the row is so narrow that its label
/// breaks.
class ButtonsBesideTexts extends MultiChildRenderObjectWidget {
  ButtonsBesideTexts({
    super.key,
    required this.place,
    required Widget texts,
    required List<Widget> buttons,
  }) : super(children: [texts, ...buttons]);

  final ButtonsPlace place;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderButtonsBesideTexts(place);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) =>
      (renderObject as _RenderButtonsBesideTexts).place = place;
}

class _PartData extends ContainerBoxParentData<RenderBox> {}

class _RenderButtonsBesideTexts extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _PartData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _PartData> {
  _RenderButtonsBesideTexts(this._place);

  static const _leastHeight = 50.0;
  static const _buttonHeight = 44.0;
  static const _gapBeside = 8.0;
  static const _gapUnder = 6.0;

  ButtonsPlace _place;
  set place(ButtonsPlace value) {
    if (value == _place) return;
    _place = value;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _PartData) child.parentData = _PartData();
  }

  @override
  void performLayout() {
    final width = constraints.maxWidth;
    final [texts, ...buttons] = getChildrenAsList();
    for (final button in buttons) {
      button.layout(
        const BoxConstraints.tightFor(height: _buttonHeight),
        parentUsesSize: true,
      );
    }
    final beside = buttons.fold(
      width - _place.gap + _gapBeside,
      (left, button) => left - _gapBeside - button.size.width,
    );
    final isBeside = buttons.isNotEmpty && beside >= _place.leastTexts;
    texts.layout(
      BoxConstraints.tightFor(
        width: isBeside ? beside : math.max(0, width - _place.textsEnd),
      ),
      parentUsesSize: true,
    );

    final textsHeight = texts.size.height;
    final double height;
    if (buttons.isEmpty || isBeside) {
      height = math.max(_leastHeight, textsHeight + _place.belowTexts);
      _putBeside(
        buttons,
        right: width,
        top: _place.isInMiddle ? (height - _buttonHeight) / 2 : 0,
      );
    } else {
      height = _putUnder(buttons, width: width, top: textsHeight + 2) + 6;
    }
    size = constraints.constrain(Size(width, height));
  }

  void _putBeside(
    List<RenderBox> buttons, {
    required double right,
    required double top,
  }) {
    var end = right;
    for (final button in buttons.reversed) {
      _put(button, Offset(end - button.size.width, top));
      end -= button.size.width + _gapBeside;
    }
  }

  /// Answers where the last line of [buttons] ends.
  double _putUnder(
    List<RenderBox> buttons, {
    required double width,
    required double top,
  }) {
    var at = Offset(0, top);
    var lineHeight = _buttonHeight;
    for (final button in buttons) {
      if (button.size.width > width) {
        button.layout(
          BoxConstraints(
            minWidth: width,
            maxWidth: width,
            minHeight: _buttonHeight,
          ),
          parentUsesSize: true,
        );
      }
      if (at.dx > 0 && at.dx + button.size.width > width) {
        at = Offset(0, at.dy + lineHeight);
        lineHeight = _buttonHeight;
      }
      lineHeight = math.max(lineHeight, button.size.height);
      _put(button, at);
      at = at.translate(button.size.width + _gapUnder, 0);
    }
    return at.dy + lineHeight;
  }

  void _put(RenderBox part, Offset at) =>
      (part.parentData! as _PartData).offset = at;

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);
}
