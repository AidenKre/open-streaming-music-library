import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

/// The motion of the pages of a tab, on every platform: a page slides in from
/// the right, and a finger can swipe it back.
///
/// The pages have no ground of their own, so the page below is cut off where
/// the one above it begins. Nothing is painted behind the two.
class PageSlide extends PageTransitionsBuilder {
  const PageSlide();

  static const _curve = Curves.fastEaseInToSlowEaseOut;

  /// The theme at [context], in which every page moves like this.
  static ThemeData themeAt(BuildContext context) {
    final theme = Theme.of(context);
    return theme.copyWith(
      pageTransitionsTheme: PageTransitionsTheme(
        builders: {theme.platform: const PageSlide()},
      ),
    );
  }

  @override
  Duration get transitionDuration =>
      CupertinoRouteTransitionMixin.kTransitionDuration;

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => _UncoveredPart(
    covering: secondaryAnimation,
    followsFinger: route.popGestureInProgress,
    child: CupertinoRouteTransitionMixin.buildPageTransitions<T>(
      route,
      context,
      animation,
      secondaryAnimation,
      child,
    ),
  );
}

/// The part of [child] at the left of the page that slides over it.
class _UncoveredPart extends StatefulWidget {
  const _UncoveredPart({
    required this.covering,
    required this.followsFinger,
    required this.child,
  });

  /// How far the page above has come, before its curve.
  final Animation<double> covering;

  /// Whether the page above is where the finger is, without a curve.
  final bool followsFinger;

  final Widget child;

  @override
  State<_UncoveredPart> createState() => _UncoveredPartState();
}

class _UncoveredPartState extends State<_UncoveredPart> {
  late CurvedAnimation _curved = _curve();

  /// As [CupertinoPageTransition] moves the page above.
  CurvedAnimation _curve() => CurvedAnimation(
    parent: widget.covering,
    curve: PageSlide._curve,
    reverseCurve: PageSlide._curve.flipped,
  );

  @override
  void didUpdateWidget(_UncoveredPart oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.covering == oldWidget.covering) return;
    _curved.dispose();
    _curved = _curve();
  }

  @override
  void dispose() {
    _curved.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ClipRect(
    clipper: _LeftOfPage(widget.followsFinger ? widget.covering : _curved),
    child: widget.child,
  );
}

class _LeftOfPage extends CustomClipper<Rect> {
  _LeftOfPage(this.page) : super(reclip: page);

  /// How much of the width the page has covered, from the right.
  final Animation<double> page;

  @override
  Rect getClip(Size size) =>
      Offset.zero & Size(size.width * (1 - page.value), size.height);

  @override
  bool shouldReclip(_LeftOfPage old) => page != old.page;
}
