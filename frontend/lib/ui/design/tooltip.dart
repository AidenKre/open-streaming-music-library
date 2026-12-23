import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'box.dart';
import 'cut_paper.dart';
import 'osml_theme.dart';
import 'text_scale_cap.dart';
import 'tokens.dart';

/// Says in a few words what [child] is, on a slip of paper beside it, while a
/// mouse is over it or the keyboard focus is shown in it.
///
/// It comes at once, and never for a touch: not for a tap, a long press, or a
/// focus that is hidden since the last touch. It stands in the nearest
/// [Overlay], below the child, or above where there is no room below, and
/// wholly on the screen. A long [message] goes on in more lines. It takes no
/// press, and [child] is laid out and pressed as without it.
///
/// The slip is in [OsmlColor.panelAlt] with a typed frame, the message in
/// [OsmlColor.text].
///
/// A screen reader hears nothing of it: the spoken label of [child] says what
/// it is.
class Tooltip extends StatefulWidget {
  const Tooltip({super.key, required this.message, required this.child})
    : assert(message != '', 'A tooltip needs a message.');

  final String message;
  final Widget child;

  @override
  State<Tooltip> createState() => _TooltipState();
}

class _TooltipState extends State<Tooltip> {
  final _slip = OverlayPortalController();
  bool _isHovered = false;
  bool _hasFocus = false;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addHighlightModeListener(_highlightModeChanged);
  }

  @override
  void dispose() {
    FocusManager.instance.removeHighlightModeListener(_highlightModeChanged);
    super.dispose();
  }

  void _highlightModeChanged(FocusHighlightMode _) => _showOrHide();

  void _setHovered(bool isHovered) {
    _isHovered = isHovered;
    _showOrHide();
  }

  void _setFocus(bool hasFocus) {
    _hasFocus = hasFocus;
    _showOrHide();
  }

  void _showOrHide() {
    final showsFocus =
        _hasFocus &&
        FocusManager.instance.highlightMode == FocusHighlightMode.traditional;
    _isHovered || showsFocus ? _slip.show() : _slip.hide();
  }

  @override
  Widget build(BuildContext context) => OverlayPortal.overlayChildLayoutBuilder(
    controller: _slip,
    overlayChildBuilder: (_, place) => IgnorePointer(
      child: ExcludeSemantics(
        child: CustomSingleChildLayout(
          delegate: _BesideChild(
            MatrixUtils.transformRect(
              place.childPaintTransform,
              Offset.zero & place.childSize,
            ),
          ),
          child: _Slip(widget.message),
        ),
      ),
    ),
    child: MouseRegion(
      hitTestBehavior: HitTestBehavior.deferToChild,
      onEnter: (_) => _setHovered(true),
      onExit: (_) => _setHovered(false),
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        includeSemantics: false,
        onFocusChange: _setFocus,
        child: widget.child,
      ),
    ),
  );
}

class _Slip extends StatelessWidget {
  const _Slip(this.message);

  final String message;

  @override
  Widget build(BuildContext context) {
    final osml = context.osml;
    return OsmlTextScaleCap(
      child: CustomPaint(
        painter: CutPaperPainter(
          color: osml.color(.panelAlt),
          cut: (seed: message.length, amplitude: 1),
        ),
        child: Box(
          seed: message.length,
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: osml.space(.md),
              vertical: osml.space(.sm),
            ),
            child: Text(
              message,
              style: osml.type(.detail).copyWith(color: osml.color(.text)),
            ),
          ),
        ),
      ),
    );
  }
}

/// Puts a slip below [child], a place in the overlay, or above it where there
/// is no room below.
class _BesideChild extends SingleChildLayoutDelegate {
  const _BesideChild(this.child);

  final Rect child;

  static const _toScreenEdge = 8.0;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints(
        maxWidth: math.min(
          280,
          math.max(0, constraints.maxWidth - 2 * _toScreenEdge),
        ),
      );

  @override
  Offset getPositionForChild(Size size, Size childSize) => positionDependentBox(
    size: size,
    childSize: childSize,
    target: child.center,
    preferBelow: true,
    verticalOffset: child.height / 2 + 8,
    margin: _toScreenEdge,
  );

  @override
  bool shouldRelayout(_BesideChild old) => child != old.child;
}
