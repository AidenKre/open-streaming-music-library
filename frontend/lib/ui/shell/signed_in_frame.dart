import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/player/player.dart';
import 'package:frontend/features/player/player_viewmodel.dart';
import 'package:frontend/features/queue/queue.dart';
import 'package:frontend/features/queue/queue_viewmodel.dart'
    show queueDockCommandsProvider, queueDockedProvider;
import 'package:frontend/features/top_bar/top_bar.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/server_blocked_reason.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/ui/browse/browse_pages.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/home/home_page.dart';
import 'package:frontend/ui/search_page.dart';
import 'package:frontend/ui/session/session_host.dart';
import 'package:frontend/ui/session_controller.dart';
import 'package:frontend/ui/shell/app_frame.dart';
import 'package:frontend/ui/shell/app_root.dart';
import 'package:frontend/ui/shell/destination_answer.dart';
import 'package:frontend/ui/shell/destination_switch.dart';
import 'package:frontend/ui/shell/frame_top_bar.dart';
import 'package:frontend/ui/shell/home_visibility.dart';
import 'package:frontend/ui/shell/hosted_frame_registration.dart';
import 'package:frontend/ui/shell/old_page_surroundings.dart';
import 'package:frontend/ui/shell/queue_place.dart';
import 'package:frontend/ui/shell/tab_navigators.dart';
import 'package:frontend/ui/shell/tab_root_place.dart';
import 'package:frontend/ui/widgets/offline_banner.dart';
import 'package:frontend/ui/widgets/pending_edits_banner.dart';
import 'package:frontend/ui/widgets/server_blocked_banner.dart';
import 'package:frontend/ui/widgets/stale_downloads_banner.dart';
import 'package:frontend/ui/widgets/top_bar_actions.dart';

/// What someone who is signed in has on screen: an `AppFrame` around the tabs
/// of the shared navigation, with the old pages and parts in it. It belongs
/// below an `AppRoot`, as the root of a `SessionHost`.
///
/// It opens the destinations of the effects queue as `openDestination` does,
/// and shows the tab and the pages that `navigationProvider` names. The roots
/// are the old Home, the old list of artists, the old Search and the queue. The
/// old three stay mounted while hidden, so each keeps its text, its chip and
/// its place. The list of artists is first built when its tab is first shown:
/// from then on it is read anew with each change of the library.
///
/// The old roots have the top bar of the frame at every width, with the
/// buttons of `topBarActionsProvider`; over a page above a root it is where the
/// switch says for that page, also while the page slides out. The root keeps
/// its place below the bar meanwhile. The old pages find in a
/// `ShellChromeInsets` what a bar or a banner covers of them, and their
/// messages float above the bottom of the frame.
///
/// A tap on what plays and 'Now playing' are for the commands of the player.
/// The queue is a tab of a frame that is not wide, and docked beside the pages
/// of a wide one, where 'Queue' opens and closes it. A wide frame without room
/// for that opens the page of the player in its place, on the shown tab.
/// Asking for the queue closes what covers a frame that docks it; a window that
/// grows wide on the Queue tab closes only the frame's own panels. The page of
/// the player has the queue itself: while it is on top the docked one is
/// hidden, and asking for the queue leaves that open or closed as it was.
///
/// A press on the shown tab closes its pages, and at its root goes to the top.
/// Search has the keyboard focus in its field when its tab is chosen and it is
/// at its root; not when a page on it closes. `HomeSuggestionsControls`
/// is told whenever the root of Home comes into sight or goes out of it, also
/// with the app itself.
class SignedInFrame extends ConsumerStatefulWidget {
  const SignedInFrame({
    super.key,
    required this.markLettering,
    required this.markLabel,
  });

  /// The app's name as the mark draws it, and as a screen reader says it.
  final String markLettering;
  final String markLabel;

  @override
  ConsumerState<SignedInFrame> createState() => _SignedInFrameState();
}

class _SignedInFrameState extends ConsumerState<SignedInFrame>
    implements DestinationOpener {
  final _tabs = GlobalKey<TabNavigatorsState>();
  final _searchPage = GlobalKey<SearchPageState>();
  double _bottomHeight = 0;
  QueuePlace _queuePlace = .tab;
  bool _wasLibraryShown = false;

  /// The page that still slides out of a tab.
  final _leaving = <ShellTab, OpenPage>{};

  @override
  void initState() {
    super.initState();
    ref.listenManual(navigationProvider, (before, now) {
      if (before != null && before.tab == now.tab) _noteLeaving(before, now);
    });
    ref.listenManual(navigationProvider.select((now) => now.tab), (_, tab) {
      if (tab == .search) _focusSearch();
    });
  }

  void _noteLeaving(NavigationState before, NavigationState now) {
    final tab = now.tab;
    final change = now.stackOf(tab).length - before.stackOf(tab).length;
    if (change < 0) _leaving[tab] = before.openPagesOf(tab).last;
    if (change > 0) _leaving.remove(tab);
  }

  void _endLeaving(OpenPage page) {
    if (_leaving[page.tab] == page) setState(() => _leaving.remove(page.tab));
  }

  /// Once the page is on screen, unless something is above its root by then.
  void _focusSearch() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!mounted) return;
    final now = ref.read(navigationProvider);
    final isAtRoot = now.tab == .search && now.pages.isEmpty;
    if (isAtRoot && ModalRoute.of(context)!.isCurrent) {
      _searchPage.currentState?.focusSearchField();
    }
  });

  /// From inside the frame, whose panel area a menu needs.
  SwitchOpener get _opener => SwitchOpener(_tabs.currentContext!, ref);

  @override
  bool takesPlaceOfScreen(Destination destination) =>
      _opener.takesPlaceOfScreen(destination);

  @override
  void open(Destination destination) =>
      destination is OpenQueue ? _openQueue() : _opener.open(destination);

  void _openQueue() {
    switch (_queuePlace) {
      case .tab:
        _opener.open(const OpenQueue());
      case .docked:
        SessionHost.closeAboveRoot(context);
        final now = ref.read(navigationProvider);
        if (!now.isPlayerOnTop(now.tab)) _showDocked();
      case .none:
        _opener.open(const OpenPlayer());
    }
  }

  /// For a window that grew wide on the Queue tab. Without room for the queue
  /// the player takes its place, but not over what covers the frame already.
  void _replaceQueueTab() {
    if (_queuePlace == .docked) {
      _showDocked();
    } else if (ModalRoute.of(context)!.isCurrent) {
      _openQueue();
    }
  }

  void _showDocked() {
    if (!ref.read(queueDockedProvider)) _toggleDocked();
  }

  void _toggleDocked() => ref.read(queueDockCommandsProvider).toggleDocked();

  void _pressQueue() => _queuePlace == .docked ? _toggleDocked() : _openQueue();

  @override
  Widget build(BuildContext context) {
    final (tab, page) = ref.watch(
      navigationProvider.select((now) => (now.tab, now.pages.lastOrNull)),
    );
    _wasLibraryShown |= tab == .library;
    final leaving = _leaving[tab]?.destination;
    final topBar = _topBarOver(leaving ?? page, tab);
    final isAtRoot = page == null && leaving == null;
    final hasTrack = ref.watch(
      playerStateProvider.select((player) => player.track != null),
    );
    final playerCommands = ref.watch(playerCommandsProvider);
    return HomeVisibility(
      // For the old parts in the bars of the frame, which has its own ground.
      child: Material(
        type: .transparency,
        child: AppFrame(
          tab: tab,
          onSelectTab: (tab) => _tabs.currentState!.pressTab(tab),
          queueCount: ref.watch(queueFollowingCountProvider),
          topBar: topBar,
          markLettering: widget.markLettering,
          markLabel: widget.markLabel,
          topBarActions: _buildTopBarActions(),
          shuffleButton: const ShuffleLibraryButton(),
          connection: const ConnectionText(),
          banners: const Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              PendingEditsBanner(),
              StaleDownloadsBanner(),
              _NoServerBanner(),
            ],
          ),
          miniPlayer: (_, openPlayer) =>
              MiniPlayerSection(onOpenPlayer: openPlayer),
          playerControls: (_, openPlayer) =>
              PlayerBarSection(onOpenPlayer: openPlayer),
          onOpenPlayer: playerCommands.tapMiniPlayer,
          onPressNowPlaying: hasTrack ? playerCommands.pressNowPlaying : null,
          onPressQueue: _pressQueue,
          isQueueOpen: ref.watch(queueDockedProvider) && page is! OpenPlayer,
          dockedQueue: const QueueDockedPanel(),
          onAskForQueue: _replaceQueueTab,
          onQueuePlaceChanged: (place) => _queuePlace = place,
          onBottomHeightChanged: (height) =>
              setState(() => _bottomHeight = height),
          child: HostedFrameRegistration(
            opener: this,
            bottomHeight: _bottomHeight,
            // A page hides from a screen reader what is drawn before it, which
            // without this would be the top bar as well.
            child: Semantics(
              container: true,
              child: OldPageSurroundings(
                child: TabNavigators(
                  key: _tabs,
                  rootOf: (rootTab) => _hasOwnHead(rootTab)
                      ? _rootOf(rootTab)
                      : TabRootPlace(
                          isHeld: rootTab != tab || !isAtRoot,
                          topBar: topBar,
                          child: _rootOf(rootTab),
                        ),
                  onPageGone: _endLeaving,
                  mountedTabs: {.home, .search, if (_wasLibraryShown) .library},
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Null stands for the root of [tab].
  FrameTopBar _topBarOver(Destination? page, ShellTab tab) {
    if (page == null) return _hasOwnHead(tab) ? .wideOnly : .always;
    return switch (ref.watch(destinationSwitchProvider)(page)) {
      OpensPage(:final topBar) => topBar,
      OpensAboveFrame() || ShowsTabRoot() || RunsAction() => .always,
    };
  }

  /// The old buttons in the ink of the frame's own words.
  List<Widget> _buildTopBarActions() {
    final style = IconButton.styleFrom(
      foregroundColor: context.osml.color(.text),
    );
    return [
      for (final action in buildTopBarActions(context, ref))
        IconButtonTheme(
          data: IconButtonThemeData(style: style),
          child: action,
        ),
    ];
  }

  /// Whether the root of [tab] draws its own head on a layout that is not wide,
  /// where an old root has the top bar of the frame.
  static bool _hasOwnHead(ShellTab tab) => switch (tab) {
    .queue => true,
    .home || .library || .search => false,
  };

  Widget _rootOf(ShellTab tab) => switch (tab) {
    .home => HomePage(onSearchActivated: () => open(const OpenSearch())),
    .library => const ArtistsBrowsePage(),
    .search => SearchPage(key: _searchPage),
    .queue => const QueuePage(),
  };
}

/// Says why there is no server: that it is blocked or, if it is not, that the
/// app is offline.
class _NoServerBanner extends ConsumerWidget {
  const _NoServerBanner();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isOffline = ref.watch(offlineModeProvider);
    return switch (ref.watch(sessionControlsProvider).serverBlocked) {
      ServerBlockedReason.none =>
        isOffline ? const OfflineBanner() : const SizedBox.shrink(),
      ServerBlockedReason.signedOut ||
      ServerBlockedReason.differentServer => const ServerBlockedBanner(),
    };
  }
}
