import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

import 'area_route.dart';
import 'inside_window.dart';
import 'window_margins.dart';

/// Something small beside [anchor], a rectangle of the window, over a page that
/// shows as it is: a menu.
///
/// It stands 4 pixels below [anchor], or above it where there is no room below,
/// and inside the window, its safe area and the on-screen keyboard. Any press
/// and any scrolling outside of it cancels it as back does, and reaches nothing
/// on the page, also while it closes. It goes too when a scroll view around the
/// place it was opened from moves, or when the route of that place leaves.
class AnchoredRoute extends AreaRoute<void> {
  AnchoredRoute({
    required super.area,
    required this.anchor,
    required this.builder,
  }) : super(blursPage: false, coversPlayer: false);

  final Rect anchor;

  /// Gets at most the room that is free.
  final WidgetBuilder builder;

  /// Those around the place this was opened from.
  final _scrollViews = <ScrollPosition>[];

  @override
  Future<void> openFrom(BuildContext context) {
    var view = Scrollable.maybeOf(context);
    while (view != null) {
      _scrollViews.add(view.position..addListener(cancelNow));
      view = Scrollable.maybeOf(view.context);
    }
    // The page keeps the callback until it is popped, the first page of a tab
    // for good.
    final menu = WeakReference(this);
    final page = ModalRoute.of(context);
    unawaited(page?.popped.then((_) => menu.target?._leaveWithPage()));
    return super.openFrom(context);
  }

  void _leaveWithPage() {
    if (isActive) cancelNow();
  }

  @override
  void didComplete(void result) {
    _leaveScrollViews();
    super.didComplete(result);
  }

  @override
  void dispose() {
    _leaveScrollViews();
    super.dispose();
  }

  void _leaveScrollViews() {
    for (final view in _scrollViews) {
      view.removeListener(cancelNow);
    }
  }

  @override
  Widget buildPanel(BuildContext context) => CustomSingleChildLayout(
    delegate: _AtAnchor(
      anchor,
      margins: windowMargins(MediaQuery.of(context)) + const EdgeInsets.all(8),
    ),
    child: Builder(builder: builder),
  );

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => FadeTransition(
    opacity: animation,
    child: Stack(
      fit: StackFit.expand,
      children: [
        BlockSemantics(
          child: Listener(
            behavior: HitTestBehavior.opaque,
            onPointerDown: (_) => cancel(),
            onPointerPanZoomStart: (_) => cancel(),
            onPointerSignal: (signal) {
              if (signal is PointerScrollEvent) cancel();
            },
          ),
        ),
        child,
      ],
    ),
  );
}

/// Below [anchor], or above it where there is no room below.
class _AtAnchor extends InsideWindow {
  const _AtAnchor(this.anchor, {required super.margins});

  final Rect anchor;

  static const _toAnchor = 4.0;

  @override
  Offset wantedIn(Rect room, Size size) {
    final below = anchor.bottom + _toAnchor;
    final above = anchor.top - _toAnchor - size.height;
    final lowest = room.bottom - size.height;
    final double top;
    if (below <= lowest) {
      top = below;
    } else {
      top = above >= room.top ? above : lowest;
    }
    return Offset(anchor.left, top);
  }

  @override
  bool shouldRelayout(_AtAnchor old) =>
      anchor != old.anchor || margins != old.margins;
}
