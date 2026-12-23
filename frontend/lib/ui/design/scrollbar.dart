import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

import 'osml_theme.dart';
import 'rough_cut.dart';
import 'tokens.dart';

const _barWidth = 13.0;
const _thumbWidth = 5.0;
const _trackWidth = 3.0;

/// A scrollbar over the right edge of [child], a view that scrolls up and down
/// with [controller]. Dragging the thumb scrolls [child], and a click on the
/// track turns a page towards it.
///
/// The bar takes a press in the last 13 pixels of the width of [child], more
/// than it draws. What is to be read or pressed in [child] ends [OsmlSpace.lg]
/// before its right edge.
///
/// A mouse and a trackpad show the bar and a finger hides it, whichever was
/// over [child] last. While it is hidden it takes no input. A finger never
/// drags the thumb: beside the bar it scrolls [child] as always.
///
/// There is no bar while all of [child] is in sight, and never a second one
/// that Flutter adds to a scroll view on a desktop.
class OsmlScrollbar extends StatefulWidget {
  const OsmlScrollbar({
    super.key,
    required this.controller,
    required this.shownAtFirst,
    required this.child,
  });

  /// The controller of the scroll view in [child], and of no other.
  final ScrollController controller;

  /// Whether the bar shows before any pointer has been over [child].
  final bool shownAtFirst;

  final Widget child;

  @override
  State<OsmlScrollbar> createState() => _OsmlScrollbarState();
}

class _OsmlScrollbarState extends State<OsmlScrollbar> {
  /// `disabled` while the bar is hidden, `hovered` and `dragged`.
  late final _states = WidgetStatesController({
    if (!widget.shownAtFirst) WidgetState.disabled,
  })..addListener(() => setState(() {}));

  bool _childScrolls = false;

  @override
  void dispose() {
    _states.dispose();
    super.dispose();
  }

  bool _metricsChanged(ScrollMetricsNotification notification) {
    final ScrollMetricsNotification(:depth, :metrics) = notification;
    final scrolls = metrics.maxScrollExtent > metrics.minScrollExtent;
    if (depth == 0 && scrolls != _childScrolls) {
      setState(() => _childScrolls = scrolls);
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final states = _states.value;
    final shown = !states.contains(WidgetState.disabled);
    final dragged = states.contains(WidgetState.dragged);
    final strongTrack = dragged || states.contains(WidgetState.hovered);

    return NotificationListener<ScrollMetricsNotification>(
      onNotification: _metricsChanged,
      child: _InteractiveBar(
        controller: widget.controller,
        states: _states,
        // The raw scrollbar shows a faded thumb again on every scroll, so a
        // hidden one has no colour instead.
        thumbColor: shown
            ? context.osml.color(dragged ? .tap : .firstInk)
            : const Color(0x00000000),
        child: Stack(
          fit: StackFit.passthrough,
          children: [
            ScrollConfiguration(
              behavior: ScrollConfiguration.of(
                context,
              ).copyWith(scrollbars: false),
              child: widget.child,
            ),
            if (shown && _childScrolls)
              Positioned(
                top: 0,
                bottom: 0,
                right: (_barWidth - _trackWidth) / 2,
                width: _trackWidth,
                child: CustomPaint(
                  painter: _TrackPainter(
                    context.osml.color(strongTrack ? .borderStrong : .border),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Draws the thumb, takes the input of the whole bar and keeps [states].
class _InteractiveBar extends RawScrollbar {
  const _InteractiveBar({
    required super.controller,
    required this.states,
    required super.thumbColor,
    required super.child,
  }) : super(
         thumbVisibility: true,
         fadeDuration: Duration.zero,
         thickness: _barWidth,
         shape: const _ThumbShape(),
         scrollbarOrientation: ScrollbarOrientation.right,
         padding: EdgeInsets.zero,
       );

  final WidgetStatesController states;

  @override
  RawScrollbarState<_InteractiveBar> createState() => _InteractiveBarState();
}

class _InteractiveBarState extends RawScrollbarState<_InteractiveBar> {
  Drag? _trackpadDrag;

  void _pointerUsed(PointerEvent event) {
    final bool hidden;
    switch (event.kind) {
      case .touch:
        hidden = true;
      case .mouse || .trackpad:
        hidden = false;
      case .stylus || .invertedStylus || .unknown:
        return;
    }
    widget.states.update(.disabled, hidden);
    // The raw scrollbar gets this same event next, before any rebuild.
    scrollbarPainter.ignorePointer = hidden;
  }

  void _pointerReleased(PointerEvent event) {
    if (event.kind == .touch) return;
    widget.states.update(.dragged, false);
    // A mouse sends no hover while its button is down.
    _updateHovered(event);
  }

  void _updateHovered(PointerEvent event) => widget.states.update(
    .hovered,
    isPointerOverScrollbar(event.position, event.kind),
  );

  @override
  void updateScrollbarPainter() {
    super.updateScrollbarPainter();
    // Not through [enableGestures], which would drop a drag that is going on.
    scrollbarPainter.ignorePointer = widget.states.value.contains(
      WidgetState.disabled,
    );
  }

  @override
  void handleHover(PointerHoverEvent event) {
    super.handleHover(event);
    _updateHovered(event);
  }

  @override
  void handleHoverExit(PointerExitEvent event) {
    super.handleHoverExit(event);
    widget.states.update(.hovered, false);
  }

  @override
  void handleThumbPressStart(Offset localPosition) {
    super.handleThumbPressStart(localPosition);
    widget.states.update(.dragged, true);
  }

  void _setUpTrackpadPan(_TrackpadPanRecognizer recognizer) => recognizer
    ..velocityTrackerBuilder = ScrollConfiguration.of(
      context,
    ).velocityTrackerBuilder(context)
    ..onStart = (details) {
      _trackpadDrag = widget.controller!.position.drag(
        details,
        () => _trackpadDrag = null,
      );
    }
    ..onUpdate = ((details) => _trackpadDrag?.update(details))
    ..onEnd = ((details) => _trackpadDrag?.end(details));

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.passthrough,
    children: [
      super.build(context),
      // In front, so that it hears of a pointer before the raw scrollbar does.
      Positioned.fill(
        child: Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: _pointerUsed,
          onPointerHover: _pointerUsed,
          onPointerSignal: _pointerUsed,
          onPointerPanZoomStart: _pointerUsed,
          onPointerUp: _pointerReleased,
          onPointerCancel: _pointerReleased,
          child: RawGestureDetector(
            behavior: HitTestBehavior.translucent,
            excludeFromSemantics: true,
            gestures: {
              _TrackpadPanRecognizer:
                  GestureRecognizerFactoryWithHandlers<_TrackpadPanRecognizer>(
                    () => _TrackpadPanRecognizer(
                      // As a mouse: for a trackpad the raw scrollbar adds a
                      // margin around the thumb, where the list gets the pan.
                      isOverBar: (place) =>
                          isPointerOverScrollbar(place, .mouse),
                    ),
                    _setUpTrackpadPan,
                  ),
            },
          ),
        ),
      ),
    ],
  );
}

/// Takes the pans of a trackpad that start over the shown bar. The raw
/// scrollbar keeps those from the list and does nothing with them.
class _TrackpadPanRecognizer extends VerticalDragGestureRecognizer {
  _TrackpadPanRecognizer({required this.isOverBar})
    : super(supportedDevices: const {.trackpad});

  final bool Function(Offset globalPosition) isOverBar;

  @override
  bool isPointerPanZoomAllowed(PointerPanZoomStartEvent event) =>
      isOverBar(event.position) && super.isPointerPanZoomAllowed(event);
}

class _TrackPainter extends CustomPainter {
  const _TrackPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) => canvas.drawPath(
    cutRoughly(Offset.zero & size, seed: 6, amplitude: 0.3),
    Paint()..color = color,
  );

  @override
  bool shouldRepaint(_TrackPainter old) => color != old.color;
}

/// Paints the thumb in the middle of the area that takes a press for it.
class _ThumbShape extends RoundedRectangleBorder {
  const _ThumbShape();

  @override
  void paintInterior(
    Canvas canvas,
    Rect rect,
    Paint paint, {
    TextDirection? textDirection,
  }) => canvas.drawPath(
    cutRoughly(
      Rect.fromCenter(
        center: rect.center,
        width: _thumbWidth,
        height: rect.height,
      ),
      seed: 7,
      amplitude: 0.4,
    ),
    paint,
  );
}
