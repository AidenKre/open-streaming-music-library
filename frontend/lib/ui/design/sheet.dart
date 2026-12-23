import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'display.dart';
import 'ink_marks.dart';
import 'layout.dart';
import 'osml_theme.dart';
import 'panel_route.dart';
import 'scrollbar.dart';
import 'tape.dart';
import 'tokens.dart';
import 'torn_sheet.dart';

/// How wide a centred [Sheet] is where the window is wider than a phone, from
/// the narrowest. In a window with less room it is as wide as that allows.
enum SheetWidth {
  narrow(440),

  /// For a question with a few lines to read.
  medium(550),

  /// For rows with buttons.
  wide(740);

  const SheetWidth(this._pixels);

  final double _pixels;
}

/// A torn sheet of paper with tape at its upper corners, in a [PanelRoute],
/// which says by its [PanelRoute.place] where the sheet stands; outside of one
/// it is centred:
///
/// - centred, on a phone with 10 pixels of page at each side, otherwise as wide
///   as [width];
/// - from the bottom, with 6 pixels of page at each side. It is torn along the
///   top only, has one strip of tape, and a grip in the middle of its top.
///
/// It is as high as its content, and at most 85% of the room it is given. Then
/// what is above [buttons] scrolls.
class Sheet extends StatelessWidget {
  const Sheet({
    super.key,
    required this.name,
    this.showsName = true,
    this.width = SheetWidth.narrow,
    required this.child,
    this.buttons = const [],
  });

  /// What a screen reader says when the sheet opens.
  final String name;

  /// Whether [name] is also printed at the head of a centred sheet, where it
  /// scrolls with [child]. A sheet from the bottom never prints it.
  final bool showsName;

  /// Has no effect on a phone or on a sheet from the bottom.
  final SheetWidth width;

  /// The content, as high as it likes. In a centred sheet it stands inside the
  /// margins of the paper; from the bottom it has the whole width of it and
  /// begins below the grip, 30 pixels from the top edge. The [buttons] follow
  /// without a gap.
  final Widget child;

  /// They stay in view at the foot of the sheet, the main one last. Those that
  /// fit stand side by side: on a phone they share the width, otherwise they
  /// stand at the right. If they do not fit, each has a line of its own, the
  /// main one on top.
  final List<Widget> buttons;

  @override
  Widget build(BuildContext context) => Semantics(
    scopesRoute: true,
    namesRoute: true,
    explicitChildNodes: true,
    label: name,
    child: OsmlLayoutBuilder(
      builder: (context, layout) => LayoutBuilder(
        builder: (context, room) => ConstrainedBox(
          constraints: BoxConstraints(maxHeight: room.maxHeight * 0.85),
          child: switch (_placeOf(context)) {
            .bottom => SizedBox(
              width: room.maxWidth - 2 * 6,
              child: _paperFromBottom(layout),
            ),
            .centred => SizedBox(
              width: _centredWidth(room.maxWidth - 2 * 10, layout),
              child: _centredPaper(_Margins.of(layout, width), layout),
            ),
          },
        ),
      ),
    ),
  );

  static PanelPlace _placeOf(BuildContext context) =>
      switch (ModalRoute.of(context)) {
        PanelRoute(:final place) => place,
        _ => .centred,
      };

  double _centredWidth(double most, OsmlLayout layout) =>
      layout.atLeast(.medium) ? math.min(width._pixels, most) : most;

  Widget _centredPaper(_Margins margins, OsmlLayout layout) => Tape.onSheet(
    child: TornSheet(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TornSheet.edgeRoom,
          Flexible(
            child: _ScrollingContent(
              padding: EdgeInsets.fromLTRB(
                margins.side,
                margins.top,
                margins.side,
                0,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (showsName) ...[
                    Display(
                      name,
                      step: margins.nameStep,
                      textAlign: margins.nameAlign,
                    ),
                    SizedBox(height: margins.belowName),
                  ],
                  child,
                ],
              ),
            ),
          ),
          if (buttons.isNotEmpty)
            Padding(
              padding: EdgeInsets.symmetric(horizontal: margins.besideButtons),
              child: _buttonLines(layout),
            ),
          SizedBox(height: margins.bottom),
        ],
      ),
    ),
  );

  Widget _paperFromBottom(OsmlLayout layout) => Tape.onBottomMenu(
    child: TornSheet.fromBottom(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const _Grip(),
          Flexible(child: _ScrollingContent(child: child)),
          if (buttons.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 0, 18, 20),
              child: _buttonLines(layout),
            ),
        ],
      ),
    ),
  );

  Widget _buttonLines(OsmlLayout layout) => _ButtonLines(
    shareWidth: !layout.atLeast(.medium),
    spacing: layout.responsive(compact: 10, medium: 14),
    children: buttons,
  );
}

/// Where the content of a centred sheet stands on the paper, and how its name
/// is printed.
class _Margins {
  const _Margins({
    required this.side,
    double? besideButtons,
    required this.top,
    required this.bottom,
    required this.belowName,
    this.nameStep = OsmlType.displaySmall,
    this.nameAlign = TextAlign.start,
  }) : besideButtons = besideButtons ?? side;

  factory _Margins.of(OsmlLayout layout, SheetWidth width) =>
      layout.atLeast(.medium)
      ? switch (width) {
          .narrow => const _Margins(
            side: 36,
            top: 15,
            bottom: 22,
            belowName: 24,
            nameStep: .display,
            nameAlign: .center,
          ),
          .medium || .wide => const _Margins(
            side: 40,
            besideButtons: 36,
            top: 32,
            bottom: 40,
            belowName: 28,
          ),
        }
      : const _Margins(side: 18, top: 20, bottom: 20, belowName: 18);

  final double side;
  final double besideButtons;

  /// Below the [TornSheet.edgeRoom].
  final double top;
  final double bottom;
  final double belowName;
  final OsmlType nameStep;
  final TextAlign nameAlign;
}

class _ScrollingContent extends StatefulWidget {
  const _ScrollingContent({
    this.padding = EdgeInsets.zero,
    required this.child,
  });

  final EdgeInsets padding;
  final Widget child;

  @override
  State<_ScrollingContent> createState() => _ScrollingContentState();
}

class _ScrollingContentState extends State<_ScrollingContent> {
  final _controller = ScrollController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => OsmlScrollbar(
    controller: _controller,
    shownAtFirst: false,
    child: SingleChildScrollView(
      controller: _controller,
      padding: widget.padding,
      child: widget.child,
    ),
  );
}

/// The typed handle at the top of a sheet from the bottom.
class _Grip extends StatelessWidget {
  const _Grip();

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: const Size(double.infinity, 30),
    painter: _GripPainter(context.osml.color(.borderStrong)),
  );
}

class _GripPainter extends CustomPainter {
  const _GripPainter(this.ink);

  final Color ink;

  @override
  void paint(Canvas canvas, Size size) {
    final middle = Offset(size.width / 2, 14);
    InkMarks(canvas, weight: FontWeight.w800)
      ..strikeLine(
        const MarkLine('=', gap: 7, size: 12),
        middle - const Offset(22, 0),
        middle + const Offset(22, 0),
        ink: ink,
        seed: 0,
      )
      ..dispose();
  }

  @override
  bool shouldRepaint(_GripPainter old) => ink != old.ink;
}

/// [children] side by side, or each on a line of its own, the last one on top,
/// when they do not fit at the width they need.
class _ButtonLines extends MultiChildRenderObjectWidget {
  const _ButtonLines({
    required this.shareWidth,
    required this.spacing,
    required super.children,
  });

  /// Whether those side by side are equally wide and fill the line. Otherwise
  /// they stand at the right.
  final bool shareWidth;
  final double spacing;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderButtonLines(shareWidth: shareWidth, spacing: spacing);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderButtonLines renderObject,
  ) => renderObject
    ..shareWidth = shareWidth
    ..spacing = spacing;
}

class _ButtonPlace extends ContainerBoxParentData<RenderBox> {}

class _RenderButtonLines extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _ButtonPlace>,
        RenderBoxContainerDefaultsMixin<RenderBox, _ButtonPlace> {
  _RenderButtonLines({required bool shareWidth, required double spacing})
    : _shareWidth = shareWidth,
      _spacing = spacing;

  static const _lineSpacing = 8.0;

  bool _shareWidth;
  set shareWidth(bool value) {
    if (value == _shareWidth) return;
    _shareWidth = value;
    markNeedsLayout();
  }

  double _spacing;
  set spacing(double value) {
    if (value == _spacing) return;
    _spacing = value;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _ButtonPlace) child.parentData = _ButtonPlace();
  }

  @override
  void performLayout() {
    final width = constraints.maxWidth;
    final buttons = getChildrenAsList();
    final gaps = _spacing * (buttons.length - 1);
    final share = (width - gaps) / buttons.length;

    for (final button in buttons) {
      button.layout(BoxConstraints(maxWidth: width), parentUsesSize: true);
    }
    final widths = [for (final button in buttons) button.size.width];
    final fit = _shareWidth
        ? widths.every((width) => width <= share)
        : widths.fold(gaps, (sum, width) => sum + width) <= width;

    if (_shareWidth || !fit) {
      final each = BoxConstraints.tightFor(width: fit ? share : width);
      for (final button in buttons) {
        button.layout(each, parentUsesSize: true);
      }
    }
    final height = fit ? _placeInLine(buttons, width) : _stack(buttons);
    size = constraints.constrain(Size(width, height));
  }

  /// Puts [buttons] side by side up to [right], and answers how high they are.
  double _placeInLine(List<RenderBox> buttons, double right) {
    final height = buttons.map((button) => button.size.height).reduce(math.max);
    var x = right;
    for (final button in buttons.reversed) {
      x -= button.size.width;
      _placeOf(button).offset = Offset(x, (height - button.size.height) / 2);
      x -= _spacing;
    }
    return height;
  }

  /// Puts [buttons] below each other, the last one on top, and answers how high
  /// they are together.
  double _stack(List<RenderBox> buttons) {
    var y = 0.0;
    for (final button in buttons.reversed) {
      _placeOf(button).offset = Offset(0, y);
      y += button.size.height + _lineSpacing;
    }
    return y - _lineSpacing;
  }

  _ButtonPlace _placeOf(RenderBox button) => button.parentData! as _ButtonPlace;

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);
}
