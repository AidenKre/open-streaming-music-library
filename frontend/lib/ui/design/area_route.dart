import 'dart:async';

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import 'layout.dart';
import 'page_frame_scope.dart';
import 'panel_area.dart';
import 'shimmer.dart';
import 'text_scale_cap.dart';

/// A route over the page that is in [area] for as long as it is open. It
/// belongs on the root navigator, above the frame, where [openFrom] puts it.
///
/// Back, Escape and the dismiss of a screen reader cancel it: it closes with
/// null. While a [PopScope] in it forbids that, they and [PanelArea.close]
/// leave it open. What lies behind it, and how that takes presses, is for
/// [buildOverPage].
///
/// It looks like the place that it is opened from: the themes there, which the
/// root navigator does not have, are around all of it.
///
/// The keyboard focus stays in it, and a key that nothing in it uses goes on to
/// the handlers above the navigator. When it has gone, the focus is where it
/// was before, or on the page when that part is gone.
abstract class AreaRoute<T> extends PopupRoute<T> {
  AreaRoute({
    required this.area,
    required bool blursPage,
    required bool coversPlayer,
  }) : _blursPage = blursPage,
       _coversPlayer = coversPlayer;

  final PanelArea area;
  final bool _blursPage;
  final bool _coversPlayer;

  OpenPanel? _openPanel;
  CapturedThemes? _themes;

  /// The focus scope of the part that opened this. It still knows which of its
  /// parts had the focus, also after the page was covered.
  FocusScopeNode? _openerScope;

  /// Builds what stands over the page. Below it the layout is that of the
  /// window, the text scale is capped, and a panel that it opens is in the same
  /// [area]. The places that load in it share one wave, as [ShimmerGroup] says.
  Widget buildPanel(BuildContext context);

  /// Builds [child], the panel, with what lies between it and the page, as far
  /// as [opening] has come.
  Widget buildOverPage(
    BuildContext context,
    Animation<double> opening,
    Widget child,
  );

  /// Takes the themes of the place that [context] is in. [openFrom] does it;
  /// who pushes this without that does it before.
  void takeThemesFrom(BuildContext context) => _themes = InheritedTheme.capture(
    from: context,
    to: Navigator.of(context, rootNavigator: true).context,
  );

  /// Opens this from the page that [context] is in, and gives what it is closed
  /// with: null when it is cancelled or removed.
  Future<T?> openFrom(BuildContext context) {
    takeThemesFrom(context);
    _openerScope = FocusScope.of(context, createDependency: false);
    return Navigator.of(context, rootNavigator: true).push(this);
  }

  /// Nothing dims the whole window.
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
  /// while the route closes.
  @override
  Widget buildModalBarrier() => const SizedBox();

  @override
  void install() {
    super.install();
    _openerScope ??= FocusManager.instance.primaryFocus?.nearestScope;
    _openPanel = area.enter(
      blursPage: _blursPage,
      coversPlayer: _coversPlayer,
      cancel: cancelNow,
      remove: () => navigator!.removeRoute(this),
    );
  }

  @override
  TickerFuture didPush() {
    final opening = super.didPush();
    // After the route's own request, which goes to the page as long as this is
    // not built.
    scheduleMicrotask(_takeFocusFromPage);
    return opening;
  }

  /// A page that is covered while it has the focus hands it on to the page
  /// around it, which would take it from this.
  void _takeFocusFromPage() {
    final scope = navigator?.focusNode.enclosingScope;
    if (scope != null && scope.hasFocus) scope.requestScopeFocus();
  }

  @override
  void didComplete(T? result) {
    super.didComplete(result);
    _openPanel?.leave();
    unawaited(_returnFocus());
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

  /// Closes this as back does. One that is closing or has another above it is
  /// left alone.
  void cancel() {
    if (isCurrent) unawaited(navigator!.maybePop());
  }

  /// Closes this, also below another one, and answers whether it went.
  bool cancelNow() {
    if (popDisposition == RoutePopDisposition.doNotPop) {
      onPopInvokedWithResult(false, null);
    } else {
      end();
    }
    return !isActive;
  }

  /// Closes this, also below another one and where a [PopScope] in it forbids
  /// the user to: what it was open for is over.
  void end() {
    if (isCurrent) {
      navigator!.pop();
    } else {
      navigator!.removeRoute(this);
    }
  }

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final overPage = Builder(
      builder: (context) => buildOverPage(context, animation, child),
    );
    return _themes?.wrap(overPage) ?? overPage;
  }

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) => Semantics(
    scopesRoute: true,
    explicitChildNodes: true,
    onDismiss: cancel,
    child: ShimmerGroup(
      child: OsmlTextScaleCap(
        child: PageFrameScope(
          panelArea: area,
          child: OsmlLayoutBuilder(
            builder: (context, _) => buildPanel(context),
          ),
        ),
      ),
    ),
  );
}
