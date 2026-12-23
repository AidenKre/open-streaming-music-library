import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/ui/design/covered_page.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/page_frame_scope.dart';
import 'package:frontend/ui/design/panel_area.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';
import 'package:frontend/ui/shell/frame_page_area.dart';
import 'package:frontend/ui/shell/frame_tabs.dart';
import 'package:frontend/ui/shell/shell_banner_region.dart';
import 'package:frontend/ui/shell/shell_chrome.dart';

/// Builds what a frame shows of the player. It calls [openPlayer] for a tap
/// that opens the player; its buttons do their work without it.
typedef PlayerPartBuilder =
    Widget Function(BuildContext context, VoidCallback openPlayer);

/// Where a frame has a place for the queue, whether it is open or not.
enum QueuePlace {
  /// In a tab of its own: the frame is below the wide class.
  tab,

  /// Docked beside the page.
  docked,

  /// Nowhere: the frame is wide, but a page beside the queue would be too
  /// narrow.
  none,
}

/// What stands around the pages of someone who is signed in.
///
/// Below the wide class, from the top: a top bar if [showsTopBar], the page
/// area with [child], the [banners], the mini player and the tabs.
///
/// From the wide class on, from the top:
///
/// - the top bar, which is always there. In one line it has the mark, the links
///   Home, Library, Search and Settings, the [topBarActions], the [bell], the
///   [shuffleButton] and the [connection]. Where the line is too narrow for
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
/// is given that one as [tab], it selects Home in the shared navigation and
/// then calls [onAskForQueue].
///
/// At every width, [child] keeps its state when the width changes. It finds in
/// its [PageFrameScope] a place for a page bar, the [PanelArea] of this frame
/// and, without a top bar, the [bell]. A page bar stands in the place of the
/// mini player, or of the whole bottom bar, for as long as its page gives it.
/// An [OsmlLayoutBuilder] in [child] has the layout of the frame's width.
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
/// them says how many there are.
///
/// While a panel is open, all but the bars at the bottom is covered. A press on
/// a tab, on 'Now playing' or on 'Queue' and a tap that opens the player first
/// close the open panels, and do nothing more when one of them stays.
class AppFrame extends ConsumerStatefulWidget {
  const AppFrame({
    super.key,
    required this.tab,
    required this.onSelectTab,
    this.queueCount,
    this.showsTopBar = false,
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

  /// Whether a frame below the wide class has a top bar, for a page without a
  /// first line of its own. It holds the [topBarActions] and, at its right end,
  /// the [bell].
  final bool showsTopBar;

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
  /// is no such button, and 'Queue' is a quiet one unless the queue is docked.
  final VoidCallback? onPressNowPlaying;

  /// Called for a press on 'Queue', whether the queue is open or not.
  final VoidCallback onPressQueue;

  /// Whether the queue is to stand beside the page. It has no effect where
  /// there is no place for it; the button 'Queue' is the primary one only while
  /// the queue is really there.
  final bool isQueueOpen;

  final Widget dockedQueue;

  /// Asks for [isQueueOpen], in place of the queue's tab that a wide frame does
  /// not have. It is called once for each time, after [onQueuePlaceChanged].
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
  static const _topBarHeight = 56.0;

  /// The room that a page needs for a line of input.
  static const _lineOfInput = 48.0;

  final _area = PanelArea();
  final _pageBarPlace = BottomSlotPlace();
  final _bannersKey = GlobalKey();
  final _barKey = GlobalKey();
  final _tabsKey = GlobalKey();
  double? _toldHeight;

  @override
  void dispose() {
    _area.dispose();
    super.dispose();
  }

  void _selectTab(ShellTab tab) {
    if (_area.close()) widget.onSelectTab(tab);
  }

  void _openPlayer() {
    if (_area.close()) widget.onOpenPlayer();
  }

  /// All three are read for each that changed, so that no sum of an old and a
  /// new height is told.
  void _tellHeights(Size _) {
    double heightOf(GlobalKey part) => part.currentContext!.size!.height;

    final tabs = heightOf(_tabsKey);
    final bar = heightOf(_barKey) + tabs;
    _area.setHeights(bar: bar, tabs: tabs);

    final height = heightOf(_bannersKey) + bar;
    if (height == _toldHeight) return;
    _toldHeight = height;
    widget.onBottomHeightChanged(height);
  }

  // A page gives its bar while it is built, so whatever builds in the layout
  // is around the page and the place of that bar.
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (_, constraints) => OsmlLayoutBuilder(
      builder: (context, layout) => layout.atLeast(.wide)
          ? throw UnimplementedError()
          : _buildParts(context, constraints.maxHeight),
    ),
  );

  Widget _buildParts(BuildContext context, double height) {
    final media = MediaQuery.of(context);
    final keyboard = media.viewInsets.bottom;
    final isTyping = keyboard > 0;
    final sides = media.padding.copyWith(top: 0, bottom: 0);

    return Padding(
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
              color: context.osml.color(.background),
              child: _InBar(insets: sides, child: _buildBar()),
            ),
          ),
          _buildHideable(
            _tabsKey,
            isHidden: isTyping,
            child: TabsGround(
              child: _InBar(
                insets: media.padding.copyWith(top: 0),
                child: FrameTabs(
                  shown: widget.tab,
                  queueCount: widget.queueCount,
                  onPress: _selectTab,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// What a panel covers: all above the bar at the bottom.
  Widget _buildPageArea(BuildContext context, double height) {
    final media = MediaQuery.of(context);
    final insets = media.padding;
    final keyboard = media.viewInsets.bottom;
    final roomBelowTopBar = height - keyboard - insets.top - _topBarHeight;
    final hasTopBar =
        widget.showsTopBar &&
        (keyboard == 0 || roomBelowTopBar >= _lineOfInput);
    return FramePageArea(
      topBar: hasTopBar
          ? _InBar(insets: insets.copyWith(bottom: 0), child: _buildTopBar())
          : null,
      minPageHeight: _lineOfInput + (hasTopBar ? 0 : insets.top),
      page: MediaQuery(
        data: media
            .removePadding(removeTop: hasTopBar, removeBottom: true)
            .removeViewInsets(removeBottom: true),
        child: PageFrameScope(
          place: _pageBarPlace,
          bell: widget.showsTopBar ? null : widget.bell,
          panelArea: _area,
          child: widget.child,
        ),
      ),
      maxBannersHeight: height * 0.3,
      banners: _buildHideable(
        _bannersKey,
        isHidden: keyboard > 0,
        child: _InBar(
          insets: insets.copyWith(top: 0, bottom: 0),
          child: _buildBanners(context),
        ),
      ),
    );
  }

  Widget _buildTopBar() => SizedBox(
    height: _topBarHeight,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        spacing: context.osml.space(.sm),
        children: [...widget.topBarActions, ?widget.bell],
      ),
    ),
  );

  Widget _buildBar() => BottomSlotView(
    place: _pageBarPlace,
    empty: Builder(
      builder: (context) => widget.miniPlayer(context, _openPlayer),
    ),
  );

  Widget _buildBanners(BuildContext context) {
    final osml = context.osml;
    return LayoutBuilder(
      builder: (_, room) => ShellBannerRegion(
        maxHeight: room.maxHeight,
        ground: osml.color(.background),
        countStyle: osml.type(.detail).copyWith(color: osml.color(.textMuted)),
        banners: widget.banners,
      ),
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

/// [child] clear of [insets], with no inset left for it to keep clear of, and
/// its text held to the cap.
class _InBar extends StatelessWidget {
  const _InBar({required this.insets, required this.child});

  final EdgeInsets insets;
  final Widget child;

  @override
  Widget build(BuildContext context) => MediaQuery.removePadding(
    context: context,
    removeLeft: true,
    removeTop: true,
    removeRight: true,
    removeBottom: true,
    child: Padding(
      padding: insets,
      child: OsmlTextScaleCap(child: child),
    ),
  );
}
