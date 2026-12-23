import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/ui/conversions_page.dart';
import 'package:frontend/ui/downloading_page.dart';
import 'package:frontend/ui/duplicates/duplicates_page.dart';
import 'package:frontend/ui/integrations/integrations_page.dart';
import 'package:frontend/ui/manage_library/manage_library_page.dart';
import 'package:frontend/ui/session/go_back_on_escape.dart';
import 'package:frontend/ui/session_controller.dart';
import 'package:frontend/ui/settings/sync_diagnostics_page.dart';
import 'package:frontend/ui/settings_page.dart';
import 'package:frontend/ui/uploads/uploads_page.dart';

/// Session-level destinations: pushed above the whole shell by the
/// session host, inside the live-session provider scope, so every one of
/// them has the session's dependencies. Other features add their own values
/// (no pre-built placeholders).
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
}

/// The page for a [SessionDestination].
Widget sessionDestinationPage(SessionDestination destination) =>
    switch (destination) {
      SessionDestination.settings => const SettingsPage(),
      SessionDestination.downloadProgress => const DownloadingPage(),
      SessionDestination.conversions => const ConversionsPage(),
      SessionDestination.syncDiagnostics => const SyncDiagnosticsPage(),
      SessionDestination.uploads => const UploadsPage(),
      SessionDestination.manageLibrary => const ManageLibraryPage(),
      SessionDestination.duplicates => const DuplicatesPage(),
      SessionDestination.integrations => const IntegrationsPage(),
    };

/// The session route host: a navigator above the shell (its root
/// route) and below the live-session scope. Session destinations and
/// session-level modals (the full player) live here; system back reaches
/// them first, then the shell's own back handling.
class SessionHost extends ConsumerStatefulWidget {
  const SessionHost({super.key, required this.root});

  /// The shell (today `AppShell`).
  final Widget root;

  /// Pushes [destination] on the nearest session host.
  static Future<void> open(
    BuildContext context,
    SessionDestination destination,
  ) async {
    final scope = context
        .getInheritedWidgetOfExactType<_SessionNavigatorScope>();
    final navigator = scope?.navigatorKey.currentState;
    if (navigator == null) return; // no live session (e.g. disposed)
    await navigator.push(
      MaterialPageRoute<void>(
        settings: RouteSettings(name: 'session/${destination.name}'),
        builder: (_) => sessionDestinationPage(destination),
      ),
    );
  }

  /// Where a sheet started from tab content opens: the session navigator,
  /// so it sits above the shell's floating chrome and closes with the
  /// session. Outside a session host, [context] itself.
  static BuildContext sheetContext(BuildContext context) {
    final scope = context
        .getInheritedWidgetOfExactType<_SessionNavigatorScope>();
    return scope?.navigatorKey.currentContext ?? context;
  }

  @override
  ConsumerState<SessionHost> createState() => _SessionHostState();
}

/// Opens a session destination from anywhere below the session host.
void openSession(BuildContext context, SessionDestination destination) {
  unawaited(SessionHost.open(context, destination));
}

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
    return _SessionNavigatorScope(
      navigatorKey: _navigatorKey,
      // Escape is back too, in the same order: the session navigator's top
      // route pops (on the shell: the active tab's route).
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: (_, event) => goBackOnEscape(event, goBack: _goBack),
        // System back: the session navigator's top route first (a session
        // destination or modal; on the shell route the shell's PopScope
        // decides: active tab detail, then the app-root policy). Never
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
              settings: const RouteSettings(name: 'session/shell'),
              builder: (_) => widget.root,
            ),
          ),
        ),
      ),
    );
  }
}

class _SessionNavigatorScope extends InheritedWidget {
  const _SessionNavigatorScope({
    required this.navigatorKey,
    required super.child,
  });

  final GlobalKey<NavigatorState> navigatorKey;

  @override
  bool updateShouldNotify(_SessionNavigatorScope old) =>
      old.navigatorKey != navigatorKey;
}
