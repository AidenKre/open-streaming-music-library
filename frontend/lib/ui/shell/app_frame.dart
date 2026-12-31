import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/services/allowed_motion.dart';
import 'package:frontend/ui/design/bottom_bar_ground.dart';
import 'package:frontend/ui/design/covered_page.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/page_frame_scope.dart';
import 'package:frontend/ui/design/panel_area.dart';
import 'package:frontend/ui/design/shimmer.dart';
import 'package:frontend/ui/shell/coverable_bar.dart';
import 'package:frontend/ui/shell/frame_banner_column.dart';
import 'package:frontend/ui/shell/frame_bottom_bar.dart';
import 'package:frontend/ui/shell/frame_insets.dart';
import 'package:frontend/ui/shell/frame_page_area.dart';
import 'package:frontend/ui/shell/frame_rain.dart';
import 'package:frontend/ui/shell/frame_tabs.dart';
import 'package:frontend/ui/shell/frame_top_bar.dart';
import 'package:frontend/ui/shell/page_keyboard.dart';
import 'package:frontend/ui/shell/queue_place.dart';
import 'package:frontend/ui/shell/shell_chrome.dart';

/// Builds what a frame shows of the player. It calls [openPlayer] for a tap
/// that opens the player; its buttons do their work without it.
typedef PlayerPartBuilder =
    Widget Function(BuildContext context, VoidCallback openPlayer);

/// What stands around the pages of someone who is signed in, and behind them.
///
/// Behind all of it lies one printed ground and on that the rain, both as large
/// as the window, whatever bars, banners or keyboard are on the screen. A part
/// without a ground of its own shows them. It rains while
/// [allowedMotionProvider] allows it. The rain lands on the upper edge of what
/// stands at the bottom: the highest banner, or without banners the bar; on a
/// wide frame always the bar. From the two ends of that edge it drips down to
/// the bottom of the window, over all that stands there. While a panel is open,
/// or anything lies over the route that the frame is on or over the whole app,
/// neither the rain nor a drip moves or asks for a frame.
///
/// Below the wide class, from the top: a top bar if [topBar] says so, the page
/// area with [child], the [banners], the mini player and the tabs. The shown
/// tab is marked, but none while the page of [OpenSettings] is open on it, or
/// while the page on top is that of [OpenGetInfo].
///
/// From the wide class on, from the top:
///
/// - the top bar, unless [topBar] says never. In one line it has the mark, the
///   links Home, Library, Search and Settings, the [topBarActions], the [bell],
///   the [shuffleButton] and the [connection]. Where the line is too narrow for
///   all of them the [connection] is left out, and then the [shuffleButton]
///   too; neither is ever cut;
/// - the page area with [child], and at its right the [dockedQueue] while
///   [isQueueOpen], where that leaves the page 760 pixels or more. The
///   [banners] lie over the right column of the page area and end at the
///   bottom bar. How high they are is in the bottom padding that [child] finds
///   in its [MediaQuery], so that it can keep what they cover within reach;
/// - the bottom bar, 62 pixels high above the safe area, with the
///   [playerControls] and the buttons 'Now playing' and 'Queue'.
///
/// The marked link is that of the shown tab, or Settings while the page of
/// [OpenSettings] is open on that tab, also below another page. A press on
/// Settings opens that page through the effects queue, and does nothing while
/// it is the page on top. There is no tab for the queue: whenever a wide frame
/// is given that one as [tab], it closes the open panels and selects Home in
/// the shared navigation, also when a panel stays. The pages on that tab move
/// on top of those of Home, so the one in front stays on screen. Where there is
/// none the queue itself was shown, and it calls [onAskForQueue].
///
/// At every width, [child] keeps its state when the width changes. It finds in
/// its [PageFrameScope] a place for a page bar and, without a top bar, the
/// [bell]. A page bar stands in the place of the mini player, or of the whole
/// bottom bar, for as long as its page gives it and is in view. Every part of
/// the frame, a page bar too, finds the [PanelArea] of this frame in its
/// [PageFrameScope]. An [OsmlLayoutBuilder] in [child] has the layout of the
/// frame's width. The whole frame is one [ShimmerGroup].
///
/// Below the wide class the page area ends where the banners begin. [child]
/// finds in its [MediaQuery] only the insets that no bar of the frame has
/// taken: that at the top is left to it when there is no top bar.
///
/// While the on-screen keyboard is up, the banners and all bars below them are
/// hidden and the page area ends at the keyboard. The top bar goes too where it
/// would leave no room for a line of input below it. The banners take at most
/// 30% of the height of the frame, and in a low one only what is left beside a
/// line of input in the page; when they need more they scroll, and a line above
/// them says how many there are. The keyboard of a panel changes none of this,
/// as [PageKeyboard] says.
///
/// While a panel is open, all but the bars at the bottom is covered. A press on
/// a tab, on 'Now playing' or on 'Queue' and a tap that opens the player first
/// close the open panels, and do nothing more when one of them stays. While a
/// panel lies over the bar above the tabs, a screen reader and the keyboard
/// focus find only the tabs of the bars at the bottom.
class AppFrame extends ConsumerStatefulWidget {
  const AppFrame({
    super.key,
    required this.tab,
    required this.onSelectTab,
    this.queueCount,
    this.topBar = FrameTopBar.wideOnly,
    required this.markLettering,
    required this.markLabel,
    this.topBarActions = const [],
    this.bell,
    this.shuffleButton,
    this.connection,
    this.banners = const [],
    required this.miniPlayer,
    required this.playerControls,
    required this.onOpenPlayer,
    required this.onPressNowPlaying,
    required this.onPressQueue,
    this.isQueueOpen = false,
    this.dockedQueue = const SizedBox.shrink(),
    required this.onAskForQueue,
    required this.onQueuePlaceChanged,
    required this.onBottomHeightChanged,
    required this.child,
  });

  /// The tab that is marked as the shown one.
  final ShellTab tab;

  /// Called for a press on any tab or on the link of one, also on the shown
  /// one.
  final ValueChanged<ShellTab> onSelectTab;

  /// The number after the name of the queue, on its tab and on its button. It
  /// is left out when this is 0 or, as unknown, null.
  final int? queueCount;

  /// At which widths the frame has a top bar over the page that [child] shows.
  final FrameTopBar topBar;

  /// The app's name as the mark draws it, and as a screen reader says it.
  final String markLettering;
  final String markLabel;

  final List<Widget> topBarActions;

  final Widget? bell;

  /// Plays the whole library. Only a wide frame shows it.
  final Widget? shuffleButton;

  /// Says whether the server is reached. Only a wide frame shows it.
  final Widget? connection;

  /// The top one first. One that has nothing to say has no height, and is not
  /// counted. Two of the same type need keys.
  final List<Widget> banners;

  /// Takes no room while what it builds has no height.
  final PlayerPartBuilder miniPlayer;

  /// Stands in the bottom bar of a wide frame. It is as high as the bar and as
  /// wide as the buttons beside it leave.
  final PlayerPartBuilder playerControls;

  /// Called for a tap on the [miniPlayer] or [playerControls] that opens the
  /// player.
  final VoidCallback onOpenPlayer;

  /// Called for a press on 'Now playing'. Null while nothing plays: then there
  /// is no such button, and 'Queue' is a quiet one, also beside a docked queue.
  final VoidCallback? onPressNowPlaying;

  /// Called for a press on 'Queue', whether the queue is open or not.
  final VoidCallback onPressQueue;

  /// Whether the queue is to stand beside the page. It has no effect where
  /// there is no place for it; the button 'Queue' is the primary one only while
  /// the queue is really there and something plays.
  final bool isQueueOpen;

  /// What it opens enters the [PanelArea] of this frame, which it finds in its
  /// [PageFrameScope], as every part does.
  final Widget dockedQueue;

  /// Asks for [isQueueOpen], in place of the root of the queue's tab, which a
  /// wide frame does not have. It is called once for each time, after
  /// [onQueuePlaceChanged].
  final VoidCallback onAskForQueue;

  /// Is told where there is a place for the queue: at first and after each
  /// change, once the frame is drawn.
  final ValueChanged<QueuePlace> onQueuePlaceChanged;

  /// Is told how much of the bottom of the window the banners and all bars
  /// below them take together, with the safe area: at first and after each
  /// change, once the frame is drawn. It is 0 while the keyboard hides them.
  final ValueChanged<double> onBottomHeightChanged;

  final Widget child;

  @override
  ConsumerState<AppFrame> createState() => _AppFrameState();
}

class _AppFrameState extends ConsumerState<AppFrame> {
  /// The room that a page needs for a line of input.
  static const _lineOfInput = 48.0;

  final _area = PanelArea();
  final _pageBarPlace = BottomSlotPlace();
  final _bannersKey = GlobalKey();
  final _barKey = GlobalKey();
  final _tabsKey = GlobalKey();

  /// How high the banners and all bars below them were in the last frame.
  final _heights = ValueNotifier((banners: 0.0, bar: 0.0));
  double? _toldHeight;

  /// Where the queue has a place in the frame that was built last.
  late QueuePlace _place;
  QueuePlace? _toldPlace;
  bool _hasLeftQueueTab = false;

  bool get _isWide => _place != .tab;

  bool get _isDocked => _place == .docked && widget.isQueueOpen;

  bool get _hasTopBar => widget.topBar.isShown(isWide: _isWide);

  @override
  void dispose() {
    _area.dispose();
    _heights.dispose();
    super.dispose();
  }

  void _selectTab(ShellTab tab) =>
      _closePanelsThen(() => widget.onSelectTab(tab));

  void _openPlayer() => _closePanelsThen(widget.onOpenPlayer);

  void _closePanelsThen(VoidCallback act) {
    if (_area.close()) act();
  }

  /// All three are read for each that changed, so that no sum of an old and a
  /// new height is told.
  void _tellHeights(Size _) {
    double heightOf(GlobalKey part) => part.currentContext!.size!.height;

    final tabs = heightOf(_tabsKey);
    final bar = heightOf(_barKey) + tabs;
    _area.setHeights(bar: bar, tabs: tabs);
    final banners = heightOf(_bannersKey);
    _heights.value = (banners: banners, bar: bar);

    final height = banners + bar;
    if (height == _toldHeight) return;
    _toldHeight = height;
    widget.onBottomHeightChanged(height);
  }

  /// Runs once the frame is drawn: what it calls may build the app anew.
  void _tellPlace(Duration _) {
    if (!mounted) return;
    if (_place != _toldPlace) {
      _toldPlace = _place;
      widget.onQueuePlaceChanged(_place);
    }
    _leaveQueueTab();
  }

  /// A wide frame has no tab for the queue: Home is shown in its place, even
  /// when a panel stays open, as the frame cannot stay on that tab.
  void _leaveQueueTab() {
    final leavesQueueTab = _isWide && widget.tab == .queue;
    if (leavesQueueTab == _hasLeftQueueTab) return;
    _hasLeftQueueTab = leavesQueueTab;
    if (!leavesQueueTab) return;
    _area.close();
    final navigation = ref.read(navigationCommandsProvider);
    if (ref.read(navigationProvider).stackOf(.queue).isNotEmpty) {
      navigation.movePages(from: .queue, to: .home);
      return;
    }
    navigation.selectTab(.home);
    widget.onAskForQueue();
  }

  /// How far below the top of the window the rain lands. Null while nothing
  /// stands at the bottom, as before the first frame and above a keyboard.
  double? _landingIn(double height) {
    final (:banners, :bar) = _heights.value;
    final standingHeight = _isWide ? bar : banners + bar;
    return standingHeight == 0 ? null : height - standingHeight;
  }

  // A page gives its bar while it is built, so whatever builds in the layout
  // is around the page and the place of that bar.
  @override
  Widget build(BuildContext context) {
    final isRaining = ref.watch(
      allowedMotionProvider.select((allowed) => allowed.rain),
    );
    return ShimmerGroup(
      child: PageKeyboard(
        area: _area,
        child: LayoutBuilder(
          builder: (_, constraints) => OsmlLayoutBuilder(
            builder: (context, layout) {
              _place = QueuePlace.of(
                constraints.maxWidth,
                isWide: layout.atLeast(.wide),
                leftInset: MediaQuery.paddingOf(context).left,
              );
              SchedulerBinding.instance.addPostFrameCallback(_tellPlace);
              final height = constraints.maxHeight;
              return _buildInRain(
                height,
                isRaining: isRaining,
                parts: _buildParts(context, height),
              );
            },
          ),
        ),
      ),
    );
  }

  /// [parts] between the ground with the rain and what drips over them.
  Widget _buildInRain(
    double height, {
    required bool isRaining,
    required Widget parts,
  }) => ValueListenableBuilder(
    valueListenable: _heights,
    builder: (_, _, parts) {
      final edge = _landingIn(height);
      return Stack(
        fit: StackFit.expand,
        children: [
          FrameGround(area: _area, isRaining: isRaining, edge: edge),
          parts!,
          if (edge != null)
            Positioned.fill(
              top: edge,
              child: FrameDrips(area: _area, isRaining: isRaining),
            ),
        ],
      );
    },
    child: parts,
  );

  Widget _buildParts(BuildContext context, double height) {
    final media = MediaQuery.of(context);
    final keyboard = media.viewInsets.bottom;
    final isTyping = keyboard > 0;
    final sidesAndBottom = media.padding.copyWith(top: 0);
    final sides = sidesAndBottom.copyWith(bottom: 0);

    return PageFrameScope(
      panelArea: _area,
      child: Padding(
        padding: EdgeInsets.only(bottom: keyboard),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: CoveredPage(
                area: _area,
                child: _buildPageArea(context, height),
              ),
            ),
            _buildHideable(
              _barKey,
              isHidden: isTyping,
              child: ColoredBox(
                color: context.osml.color(_isWide ? .panel : .background),
                child: FrameInsets(
                  insets: _isWide ? sidesAndBottom : sides,
                  child: CoverableBar(area: _area, child: _buildBar()),
                ),
              ),
            ),
            _buildHideable(
              _tabsKey,
              isHidden: isTyping,
              child: _isWide
                  ? const SizedBox.shrink()
                  : BottomBarGround(
                      child: FrameInsets(
                        insets: sidesAndBottom,
                        child: Consumer(
                          builder: (_, ref, _) {
                            final marksNone = ref.watch(
                              navigationProvider.select(
                                (now) =>
                                    now.isInSettings(widget.tab) ||
                                    now.stackOf(widget.tab).lastOrNull
                                        is OpenGetInfo,
                              ),
                            );
                            return FrameTabs(
                              shown: marksNone ? null : widget.tab,
                              queueCount: widget.queueCount,
                              onPress: _selectTab,
                            );
                          },
                        ),
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  /// What a panel covers: all above the bar at the bottom.
  Widget _buildPageArea(BuildContext context, double height) {
    final media = MediaQuery.of(context);
    final insets = media.padding;
    final keyboard = media.viewInsets.bottom;
    final topBarHeight = FrameTopBar.heightOf(isWide: _isWide);
    final roomBelowTopBar = height - keyboard - insets.top - topBarHeight;
    final showsTopBar =
        _hasTopBar && (keyboard == 0 || roomBelowTopBar >= _lineOfInput);
    final inPageArea = media
        .removePadding(removeTop: showsTopBar, removeBottom: true)
        .removeViewInsets(removeBottom: true);
    return FramePageArea(
      topBar: showsTopBar
          ? FrameInsets(
              insets: insets.copyWith(bottom: 0),
              child: _isWide
                  ? _buildWideTopBar()
                  : CompactTopBar(
                      actions: widget.topBarActions,
                      bell: widget.bell,
                    ),
            )
          : null,
      minPageHeight: _lineOfInput + (showsTopBar ? 0 : insets.top),
      page: _buildPage(inPageArea.removePadding(removeRight: _isDocked)),
      docked: _isDocked
          ? SizedBox(
              width: QueuePlace.dockedWidth,
              child: MediaQuery(
                data: inPageArea.removePadding(removeLeft: true),
                child: widget.dockedQueue,
              ),
            )
          : null,
      maxBannersHeight: height * 0.3,
      bannersLieOverPage: _isWide,
      banners: _buildHideable(
        _bannersKey,
        isHidden: keyboard > 0,
        child: FrameInsets(
          insets: insets.copyWith(
            top: 0,
            right: _isDocked ? 0 : null,
            bottom: 0,
          ),
          child: FrameBannerColumn(
            isWide: _isWide,
            isQueueDocked: _isDocked,
            banners: widget.banners,
          ),
        ),
      ),
    );
  }

  Widget _buildPage(MediaQueryData media) => ValueListenableBuilder(
    valueListenable: _heights,
    builder: (_, heights, page) => MediaQuery(
      data: _isWide
          ? media.copyWith(
              padding: media.padding.copyWith(bottom: heights.banners),
            )
          : media,
      child: page!,
    ),
    child: PageFrameScope(
      place: _pageBarPlace,
      bell: _hasTopBar ? null : widget.bell,
      child: widget.child,
    ),
  );

  Widget _buildWideTopBar() => WideTopBar(
    tab: widget.tab,
    onPressTab: _selectTab,
    markLettering: widget.markLettering,
    markLabel: widget.markLabel,
    actions: widget.topBarActions,
    bell: widget.bell,
    shuffleButton: widget.shuffleButton,
    connection: widget.connection,
  );

  /// Above the tabs the foot of the bar is a strip of the page's colour, so
  /// that their torn edge is seen against it. Where no bar stands the strip is
  /// cut off, and the rain shows there.
  Widget _buildBar() => Stack(
    fit: StackFit.passthrough,
    children: [
      BottomSlotView(
        place: _pageBarPlace,
        empty: Builder(
          builder: (context) => _isWide
              ? BottomBarGround(child: _buildWideBar(context))
              : widget.miniPlayer(context, _openPlayer),
        ),
      ),
      if (!_isWide)
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: IgnorePointer(
            child: ColoredBox(
              color: context.osml.color(.background),
              child: BottomBarGround.edgeRoom,
            ),
          ),
        ),
    ],
  );

  Widget _buildWideBar(BuildContext context) {
    final pressNowPlaying = widget.onPressNowPlaying;
    return WideBottomBar(
      controls: widget.playerControls(context, _openPlayer),
      queueCount: widget.queueCount,
      isQueueDocked: _isDocked,
      onPressNowPlaying: pressNowPlaying == null
          ? null
          : () => _closePanelsThen(pressNowPlaying),
      onPressQueue: () => _closePanelsThen(widget.onPressQueue),
    );
  }

  /// [child], which has no height while it is hidden and keeps its state.
  Widget _buildHideable(
    GlobalKey key, {
    required bool isHidden,
    required Widget child,
  }) => MeasuredSize(
    key: key,
    onChange: _tellHeights,
    child: Visibility(visible: !isHidden, maintainState: true, child: child),
  );
}
