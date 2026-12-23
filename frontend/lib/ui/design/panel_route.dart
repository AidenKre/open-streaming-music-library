import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import 'layout.dart';
import 'osml_theme.dart';
import 'page_frame_scope.dart';
import 'panel_area.dart';
import 'text_scale_cap.dart';
import 'tokens.dart';

/// Where a panel stands, and with it what it leaves clear of the bar and how
/// the page behind it shows.
enum PanelPlace {
  /// In the middle of what the bar with its tabs leaves free, over a blurred
  /// page.
  centred(blursPage: true, coversPlayer: false),

  /// Down on the tabs, over the rest of the bar and a sharp page, which is
  /// dimmed a little less in the dark theme.
  bottom(blursPage: false, coversPlayer: true);

  const PanelPlace({required bool blursPage, required bool coversPlayer})
    : _blursPage = blursPage,
      _coversPlayer = coversPlayer;

  final bool _blursPage;
  final bool _coversPlayer;
}

/// A panel over the page, above a scrim that dims it: a sheet or a dialog. It
/// belongs on the root navigator, above the frame.
///
/// It is in [area] for as long as it is open. The panel ends at the top edge of
/// what [place] leaves clear of the [PanelArea.clearHeights], and follows it.
/// So does the scrim, but it goes down to the tabs under every panel while
/// [PanelArea.isPlayerCovered]. Below the scrim everything takes presses and is
/// read by a screen reader as if no panel were open; where nothing is left
/// clear, it covers the whole window. Above its edge a screen reader finds only
/// the top panel, as the frame hides from it what the [area] says is covered.
///
/// Back, Escape, a press on the scrim and the dismiss of a screen reader cancel
/// the panel: it closes with null. While a [PopScope] in it forbids that, they
/// and [PanelArea.close] leave it open. A panel that is closing still takes the
/// presses on its scrim, so a second one reaches nothing behind it.
///
/// The keyboard focus stays in the panel, and a key that nothing in it uses
/// goes on to the handlers above the navigator. When the panel has gone, the
/// focus is where it was before, or on the page when that part is gone.
class PanelRoute<T> extends PopupRoute<T> {
  PanelRoute({
    required this.area,
    this.place = PanelPlace.centred,
    required this.builder,
    this.onClosed,
  });

  final PanelArea area;
  final PanelPlace place;

  /// Builds the panel, which gets at most the room that the bar, the safe area
  /// and the on-screen keyboard leave free, and may be smaller. Below it the
  /// layout is that of the window, the text scale is capped, and a panel that
  /// it opens is in the same [area].
  final WidgetBuilder builder;

  /// Called once with what the panel is closed with, null also when the route
  /// is removed. It may open the next panel.
  final void Function(T? result)? onClosed;

  OpenPanel? _openPanel;

  /// The focus scope of the part that opened the panel. It still knows which of
  /// its parts had the focus, also after the page was covered.
  FocusScopeNode? _openerScope;

  /// The scrim has the colour, as it does not reach over the whole window.
  @override
  Color? get barrierColor => null;

  /// Escape asks for this.
  @override
  bool get barrierDismissible => true;

  @override
  String? get barrierLabel => null;

  @override
  Duration get transitionDuration => const Duration(milliseconds: 150);

  /// Nothing: this one would cover the whole window, and let a press through
  /// while the panel closes. The scrim is in [buildTransitions].
  @override
  Widget buildModalBarrier() => const SizedBox();

  @override
  void install() {
    super.install();
    _openerScope ??= FocusManager.instance.primaryFocus?.nearestScope;
    _openPanel = area.enter(
      blursPage: place._blursPage,
      coversPlayer: place._coversPlayer,
      cancel: _cancelNow,
      remove: () => navigator!.removeRoute(this),
    );
  }

  @override
  TickerFuture didPush() {
    final opening = super.didPush();
    // After the route's own request, which goes to the page as long as the
    // panel is not built.
    scheduleMicrotask(_takeFocusFromPage);
    return opening;
  }

  /// A page that is covered while it has the focus hands it on to the page
  /// around it, which would take it from the panel.
  void _takeFocusFromPage() {
    final scope = navigator?.focusNode.enclosingScope;
    if (scope != null && scope.hasFocus) scope.requestScopeFocus();
  }

  @override
  void didComplete(T? result) {
    super.didComplete(result);
    _openPanel?.leave();
    unawaited(_returnFocus());
    // The navigator takes no new route until this call is over.
    if (onClosed case final onClosed?) {
      scheduleMicrotask(() => onClosed(result));
    }
  }

  @override
  void dispose() {
    _openPanel?.leave();
    super.dispose();
  }

  /// The page takes no focus until the frame in which it is uncovered. Until
  /// then the navigator can give it only to something around the page.
  Future<void> _returnFocus() async {
    await SchedulerBinding.instance.endOfFrame;
    final opener = _openerScope;
    final focused = FocusManager.instance.primaryFocus;
    if (opener != null && opener.ancestors.contains(focused)) {
      opener.requestFocus();
    }
  }

  /// Closes the panel as back does. One that is closing or has another above it
  /// is left alone.
  void _cancel() {
    if (isCurrent) unawaited(navigator!.maybePop());
  }

  /// Closes the panel, also below another one, and answers whether it went.
  bool _cancelNow() {
    if (popDisposition == RoutePopDisposition.doNotPop) {
      onPopInvokedWithResult(false, null);
    } else if (isCurrent) {
      navigator!.pop();
    } else {
      navigator!.removeRoute(this);
    }
    return !isActive;
  }

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) => Semantics(
    scopesRoute: true,
    explicitChildNodes: true,
    onDismiss: _cancel,
    child: OsmlTextScaleCap(
      child: PageFrameScope(
        panelArea: area,
        child: OsmlLayoutBuilder(
          builder: (_, _) => _PanelRoom(
            area: area,
            place: place,
            child: Builder(builder: builder),
          ),
        ),
      ),
    ),
  );

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => FadeTransition(
    opacity: animation,
    child: _OverScrim(
      area: area,
      place: place,
      onCancel: _cancel,
      child: child,
    ),
  );
}

/// Builds with the height that a panel in [place] leaves clear at the bottom of
/// the window.
class _ClearHeightBuilder extends StatelessWidget {
  const _ClearHeightBuilder({
    required this.area,
    required this.place,
    required this.builder,
  });

  final PanelArea area;
  final PanelPlace place;
  final Widget Function(BuildContext context, double clear) builder;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: area.clearHeights,
    builder: (context, heights, _) => builder(context, switch (place) {
      .centred => heights.bar,
      .bottom => heights.tabs,
    }),
  );
}

/// [child] with the scrim behind it.
class _OverScrim extends StatelessWidget {
  const _OverScrim({
    required this.area,
    required this.place,
    required this.onCancel,
    required this.child,
  });

  final PanelArea area;
  final PanelPlace place;
  final VoidCallback onCancel;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final isTop = ModalRoute.isCurrentOf(context) ?? true;
    final OsmlColor color = switch (place) {
      .centred => .scrim,
      .bottom => .bottomSheetScrim,
    };

    return Stack(
      fit: StackFit.expand,
      children: [
        ValueListenableBuilder(
          valueListenable: area.isPlayerCovered,
          builder: (_, isCovered, _) => _ClearHeightBuilder(
            area: area,
            place: isCovered ? .bottom : place,
            builder: (context, clear) => Padding(
              padding: EdgeInsets.only(bottom: clear),
              // With a bar the frame hides what is covered of it and of the
              // page, and the rest of the bar is read.
              child: BlockSemantics(
                blocking: isTop && clear == 0,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  excludeFromSemantics: true,
                  onTap: onCancel,
                  child: ColoredBox(color: context.osml.color(color)),
                ),
              ),
            ),
          ),
        ),
        ExcludeSemantics(
          excluding: !isTop,
          // A panel reaches below the scrim of one above it that is in another
          // area and leaves more clear.
          child: IgnorePointer(ignoring: !isTop, child: child),
        ),
      ],
    );
  }
}

/// Gives [child] the room that is free, and puts it in its [place] there.
class _PanelRoom extends StatelessWidget {
  const _PanelRoom({
    required this.area,
    required this.place,
    required this.child,
  });

  final PanelArea area;
  final PanelPlace place;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final window = MediaQuery.of(context);
    final safe = window.padding;

    return _ClearHeightBuilder(
      area: area,
      place: place,
      builder: (_, clear) => Padding(
        padding: safe.copyWith(
          bottom: [
            clear,
            safe.bottom,
            window.viewInsets.bottom,
          ].reduce(math.max),
        ),
        child: MediaQuery(
          data: window
              .removePadding(
                removeLeft: true,
                removeTop: true,
                removeRight: true,
                removeBottom: true,
              )
              .removeViewInsets(removeBottom: true),
          child: Align(
            alignment: switch (place) {
              .centred => Alignment.center,
              .bottom => Alignment.bottomCenter,
            },
            child: child,
          ),
        ),
      ),
    );
  }
}

/// Opens a [PanelRoute] on the root navigator, in the [PanelArea] of the page
/// that [context] is in, and gives what the panel is closed with: null when it
/// is cancelled or removed.
Future<T?> showPanel<T>(
  BuildContext context, {
  PanelPlace place = PanelPlace.centred,
  required WidgetBuilder builder,
}) => Navigator.of(context, rootNavigator: true).push(
  PanelRoute<T>(
    area: PageFrameScope.panelAreaOf(context),
    place: place,
    builder: builder,
  ).._openerScope = FocusScope.of(context, createDependency: false),
);
