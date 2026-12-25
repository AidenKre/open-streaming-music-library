import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/ui/navigation/ask_for_destination.dart';
import 'package:frontend/ui/session/go_back_on_escape.dart';
import 'package:frontend/ui/session_controller.dart';

/// The pages that the old pages open with [openSession].
enum SessionDestination {
  settings,

  /// The Downloading page (download queue progress) — distinct from Home's
  /// `downloaded` entry point.
  downloadProgress,

  /// Reached from Settings -> Library tools.
  conversions,

  /// Reached from Settings -> Sync & storage.
  syncDiagnostics,

  /// The Uploads page: a top-bar action, shown with the server's
  /// `uploads` feature block.
  uploads,

  /// Manage library: reached from Settings -> Library tools.
  manageLibrary,

  /// Possible duplicates: reached from Settings -> Library tools.
  duplicates,

  /// Integrations (Last.fm): reached from Settings -> Library
  /// tools.
  integrations,

  /// Reached from Settings -> About.
  licences,
}

Destination _destinationOf(SessionDestination destination) =>
    switch (destination) {
      SessionDestination.settings => const OpenSettings(),
      SessionDestination.downloadProgress => const OpenDownloads(),
      SessionDestination.conversions => const OpenConversions(),
      SessionDestination.syncDiagnostics => const OpenSyncDiagnostics(),
      SessionDestination.uploads => const OpenUploads(),
      SessionDestination.manageLibrary => const OpenManageLibrary(),
      SessionDestination.duplicates => const OpenDuplicates(),
      SessionDestination.integrations => const OpenIntegrations(),
      SessionDestination.licences => const OpenLicences(),
    };

/// The session route host: a navigator with [root] as its first route, below
/// the live-session scope. The old pages that cover the whole frame and the old
/// sheets (the full player) are above that; system back reaches them first,
/// then what [root] does with it.
class SessionHost extends ConsumerStatefulWidget {
  const SessionHost({super.key, required this.root, required this.pageOf});

  /// The frame with the tabs.
  final Widget root;

  /// Builds the page of a destination for [openOnTop].
  final Widget Function(BuildContext context, Destination destination) pageOf;

  /// Puts [page] on top of all that is on the nearest session host. Does
  /// nothing where there is none.
  static void push(BuildContext context, Widget page) => unawaited(
    _SessionNavigatorScope.of(context)?.navigatorKey.currentState?.push(
      MaterialPageRoute<void>(builder: (_) => page),
    ),
  );

  /// Opens [destination] for a caller that itself lies above the root: when
  /// [context] is on a route of the nearest session host other than the first,
  /// and on no navigator inside that route, the page that [pageOf] builds is
  /// put on top of it, and Back returns to the caller. The answer is then true.
  ///
  /// For any other caller nothing happens and the answer is false.
  static bool openOnTop(BuildContext context, Destination destination) {
    final scope = _SessionNavigatorScope.of(context);
    final caller = ModalRoute.of(context);
    if (scope == null || caller == null || caller.isFirst) return false;
    if (caller.navigator != scope.navigatorKey.currentState) return false;
    push(context, scope.pageOf(context, destination));
    return true;
  }

  /// Closes all that lies above the root of the nearest session host, with the
  /// dialogs that are open over the whole app. None can refuse; whoever waits
  /// for an answer gets null, as from Cancel. What is open inside the root
  /// stays. Does nothing where there is no session host.
  static void closeAboveRoot(BuildContext context) {
    final host = _SessionNavigatorScope.of(context)?.navigatorKey.currentState;
    if (host == null) return;
    final app = Navigator.of(context, rootNavigator: true);
    // A pop, unlike back, does not ask the route.
    for (final navigator in [app, host]) {
      navigator.popUntil((route) => route.isFirst);
    }
  }

  /// Where a sheet started from tab content opens: the session navigator,
  /// so it sits above the bars of the frame and closes with the session.
  /// Outside a session host, [context] itself.
  static BuildContext sheetContext(BuildContext context) =>
      _SessionNavigatorScope.of(context)?.navigatorKey.currentContext ??
      context;

  /// Whether nothing lies over the nearest session host, as a dialog over the
  /// whole app does. What lies on its own navigator does not count. [context]
  /// rebuilds with it. True where there is no session host.
  static bool isInFrontOf(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<_SessionNavigatorScope>()
          ?.isInFront ??
      true;

  @override
  ConsumerState<SessionHost> createState() => _SessionHostState();
}

/// Asks for [destination] through the effects queue, from anywhere in the
/// provider scope of the session.
void openSession(BuildContext context, SessionDestination destination) =>
    askForDestination(context, _destinationOf(destination));

class _SessionHostState extends ConsumerState<SessionHost> {
  final _navigatorKey = GlobalKey<NavigatorState>(debugLabel: 'session');

  @override
  void initState() {
    super.initState();
    // One named step of the session host: the initial sync. After
    // this build (the sync publishes provider state immediately).
    unawaited(
      Future.microtask(() {
        if (mounted) {
          unawaited(ref.read(sessionControlsProvider).onSessionActivated());
        }
      }),
    );
  }

  void _goBack() => unawaited(_navigatorKey.currentState?.maybePop());

  @override
  Widget build(BuildContext context) {
    // Escape is back too, in the same order: the session navigator's top
    // route pops (at the root: the page of the shown tab).
    final host = Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: (_, event) => goBackOnEscape(event, goBack: _goBack),
      // System back: the session navigator's top route first (an old page
      // or a sheet; at the root its own PopScope decides: the page of the
      // shown tab, then the app-root policy). Never
      // `canPop: true`: a NavigatorPopHandler derives it from the last
      // nested-navigator notification, which goes stale across tab
      // switches and would let back exit the app.
      child: PopScope<Object?>(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _goBack();
        },
        child: Navigator(
          key: _navigatorKey,
          onGenerateRoute: (_) => MaterialPageRoute<void>(
            settings: const RouteSettings(name: 'session/root'),
            builder: (_) => widget.root,
          ),
        ),
      ),
    );
    // When something comes to lie over the route, only the scope is built anew
    // and [host] stays as it is.
    return Builder(
      builder: (context) => _SessionNavigatorScope(
        navigatorKey: _navigatorKey,
        pageOf: widget.pageOf,
        isInFront: ModalRoute.isCurrentOf(context) ?? true,
        child: host,
      ),
    );
  }
}

class _SessionNavigatorScope extends InheritedWidget {
  const _SessionNavigatorScope({
    required this.navigatorKey,
    required this.pageOf,
    required this.isInFront,
    required super.child,
  });

  final GlobalKey<NavigatorState> navigatorKey;
  final Widget Function(BuildContext context, Destination destination) pageOf;
  final bool isInFront;

  /// That of the nearest session host; [context] does not rebuild with it.
  static _SessionNavigatorScope? of(BuildContext context) =>
      context.getInheritedWidgetOfExactType<_SessionNavigatorScope>();

  @override
  bool updateShouldNotify(_SessionNavigatorScope old) =>
      old.navigatorKey != navigatorKey ||
      old.pageOf != pageOf ||
      old.isInFront != isInFront;
}
