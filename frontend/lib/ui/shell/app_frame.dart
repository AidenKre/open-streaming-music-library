import 'package:flutter/widgets.dart';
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

/// Builds the mini player. It calls [openPlayer] for a tap that opens the
/// player; its buttons do their work without it.
typedef MiniPlayerBuilder =
    Widget Function(BuildContext context, VoidCallback openPlayer);

/// What stands around the pages of someone who is signed in. From the top: a
/// top bar if [showsTopBar], the page area with [child], the [banners], the
/// mini player and the tabs.
///
/// [child] finds in its [PageFrameScope] a place for a page bar, the
/// [PanelArea] of this frame and, without a top bar, the [bell]. A page bar
/// stands in the place of the mini player for as long as its page gives it.
/// An [OsmlLayoutBuilder] in [child] has the layout of the frame's width.
///
/// The page area ends where the banners begin. [child] finds in its
/// [MediaQuery] only the insets that no bar of the frame has taken: that at
/// the top is left to it when there is no top bar.
///
/// While the on-screen keyboard is up, the banners, the mini player and the
/// tabs are hidden and the page area ends at the keyboard. The top bar goes too
/// where it would leave no room for a line of input below it. The banners take
/// at most 30% of the height of the frame, and in a low one only what is left
/// beside a line of input in the page; when they need more they scroll, and a
/// line above them says how many there are.
///
/// While a panel is open, all but the mini player or page bar and the tabs is
/// covered. A press on a tab and a tap that opens the player first close the
/// open panels, and do nothing more when one of them stays.
class AppFrame extends StatefulWidget {
  const AppFrame({
    super.key,
    required this.tab,
    required this.onSelectTab,
    this.queueCount,
    this.showsTopBar = false,
    this.topBarActions = const [],
    this.bell,
    this.banners = const [],
    required this.miniPlayer,
    required this.onOpenPlayer,
    required this.onBottomHeightChanged,
    required this.child,
  });

  /// The tab that is marked as the shown one.
  final ShellTab tab;

  /// Called for a press on any tab, also on the shown one.
  final ValueChanged<ShellTab> onSelectTab;

  /// The number after the name of the queue's tab, which is left out when this
  /// is 0 or, as unknown, null.
  final int? queueCount;

  /// Whether the frame has a top bar, for a page without a first line of its
  /// own. It holds the [topBarActions] and, at its right end, the [bell].
  final bool showsTopBar;

  final List<Widget> topBarActions;

  final Widget? bell;

  /// The top one first. One that has nothing to say has no height, and is not
  /// counted. Two of the same type need keys.
  final List<Widget> banners;

  /// Takes no room while what it builds has no height.
  final MiniPlayerBuilder miniPlayer;

  final VoidCallback onOpenPlayer;

  /// Is told how much of the bottom of the window the banners, the mini player
  /// or page bar and the tabs take together, with the safe area below them: at
  /// first and after each change, once the frame is drawn. It is 0 while the
  /// keyboard hides them.
  final ValueChanged<double> onBottomHeightChanged;

  final Widget child;

  @override
  State<AppFrame> createState() => _AppFrameState();
}

class _AppFrameState extends State<AppFrame> {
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
      builder: (context, _) => _buildParts(context, constraints.maxHeight),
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
