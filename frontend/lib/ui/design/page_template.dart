import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter/widgets.dart';

import 'below_page_head.dart';
import 'layout.dart';
import 'page_frame_scope.dart';
import 'page_head.dart';
import 'page_header.dart';
import 'page_scroll.dart';
import 'page_slim_head_bar.dart';
import 'page_spec.dart';
import 'refresh_button.dart';
import 'scrollbar.dart';
import 'shimmer.dart';
import 'text_scale_cap.dart';

/// For scroll views of covers: they build one screen past the visible one, so
/// those covers load ahead and no others.
const ScrollCacheExtent coverScrollCacheExtent = ScrollCacheExtent.viewport(1);

/// The one frame of every page: draws [spec] as a header and, below it, the
/// slivers of its body, in one scroll view with an [OsmlScrollbar] that builds
/// ahead as [coverScrollCacheExtent] says.
///
/// The header scrolls away with the body, but for what the spec says stays. The
/// template has no ground: what lies behind the page shows through, and the
/// body is not drawn behind what stays. It keeps clear of the padding of
/// [MediaQuery], and holds all text in it as [OsmlTextScaleCap] does.
///
/// From the [PageFrameScope] above it takes the bell, the place for the bottom
/// slot, the offset to start at and whether the scrollbar shows at first. It
/// tells the scope each new offset, and goes to its top when the scope's count
/// rises. Without a scope it starts at its top; without a place for it, it
/// draws the bottom slot itself, along its lower edge and below the end of the
/// body.
///
/// All refresh buttons on the page are busy together, as [RefreshScope] says,
/// and its places that load share one wave, as [ShimmerGroup] says.
///
/// While the slim head stays shown, or stays hidden, scrolling builds neither
/// that nor the header again.
class PageTemplate extends StatefulWidget {
  const PageTemplate(this.spec, {super.key});

  final PageSpec spec;

  @override
  State<PageTemplate> createState() => _PageTemplateState();
}

class _PageTemplateState extends State<PageTemplate> {
  /// Null until the scope above is read for the first time.
  PageScrollController? _scroll;
  final _headerKeys = PageHeaderKeys();
  final _isSlim = ValueNotifier(false);

  int? _toTopCount;

  /// The offset at which the page last had each list value.
  final _offsets = <Object?, double>{};

  /// Whether the page has just done a step of its own way back.
  bool _hasSteppedBack = false;

  static const _top = StartAtOffset(0);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final before = _toTopCount;
    final count = _toTopCount = PageFrameScope.toTopCountOf(context);
    if (_scroll case final scroll?) {
      if (before != null && count != null && count > before) scroll.land(_top);
    } else {
      final kept = PageFrameScope.startOffsetOf(context);
      _scroll = PageScrollController(
        start: widget.spec.start ?? StartAtOffset(kept ?? 0),
      );
    }
  }

  @override
  void didUpdateWidget(PageTemplate oldWidget) {
    super.didUpdateWidget(oldWidget);
    final value = widget.spec.listValue;
    final before = oldWidget.spec.listValue;
    if (value == before) return;
    _offsets[before] = _scroll!.offset;
    final earlier = _hasSteppedBack ? _offsets[value] : null;
    _hasSteppedBack = false;
    _scroll!.land(earlier == null ? _top : StartAtOffset(earlier));
  }

  @override
  void dispose() {
    _scroll?.dispose();
    _isSlim.dispose();
    super.dispose();
  }

  /// Whether the page did a step of its own way back.
  bool _stepBack() {
    if (!(widget.spec.onBack?.call() ?? false)) return false;
    _hasSteppedBack = true;
    WidgetsBinding.instance
      ..addPostFrameCallback((_) => _hasSteppedBack = false)
      ..ensureVisualUpdate();
    return true;
  }

  void _wasAskedToPop(bool didPop, Object? result) {
    // Without a step of its own the page did not refuse: another part of the
    // route did.
    if (didPop || widget.spec.onBack == null || _stepBack()) return;
    final navigator = Navigator.of(context);
    if (navigator.canPop()) navigator.pop(result);
  }

  void _exit() => Navigator.of(context).maybePop().ignore();

  /// Comes after every layout in which the page has scrolled or has another
  /// height.
  bool _metricsChanged(ScrollMetricsNotification notification) {
    if (notification.depth != 0) return false;
    final offset = notification.metrics.pixels;
    _isSlim.value = _scroll!.head.isSlimAt(offset);
    PageFrameScope.reportOffset(context, offset);
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final slot = switch (widget.spec.bottomSlot) {
      null => null,
      final slot => OsmlTextScaleCap(child: slot),
    };
    final hasPlace = PageFrameScope.placeOf(context) != null;
    return OsmlTextScaleCap(
      child: ShimmerGroup(
        child: RefreshScope(
          child: PopScope(
            canPop: widget.spec.onBack == null,
            onPopInvokedWithResult: _wasAskedToPop,
            // It must not be below the layout builder, see there.
            child: PageBottomSlot(
              slot: slot,
              child: OsmlLayoutBuilder(
                builder: (context, layout) => _InsidePadding(
                  builder: (padding) => Column(
                    children: [
                      Expanded(
                        child: _buildScrollView(
                          isWide: layout.atLeast(.wide),
                          top: padding.top,
                          bottom: slot == null || hasPlace ? padding.bottom : 0,
                        ),
                      ),
                      if (slot != null && !hasPlace)
                        Padding(
                          padding: EdgeInsets.only(bottom: padding.bottom),
                          child: slot,
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildScrollView({
    required bool isWide,
    required double top,
    required double bottom,
  }) => NotificationListener<ScrollMetricsNotification>(
    onNotification: _metricsChanged,
    child: OsmlScrollbar(
      controller: _scroll!,
      shownAtFirst: PageFrameScope.showsScrollbarOf(context),
      child: CustomScrollView(
        controller: _scroll,
        scrollCacheExtent: coverScrollCacheExtent,
        slivers: [
          PageHead(
            padding: top,
            extents: _scroll!.head,
            hasOwnEnd: widget.spec.headerEnd != null,
            parts: _headParts(isWide: isWide),
          ),
          const PageHeadCover(),
          _AbovePadding(
            bottom: bottom,
            sliver: BelowPageHead(slivers: widget.spec.body),
          ),
          SliverPadding(padding: EdgeInsets.only(bottom: bottom)),
        ],
      ),
    ),
  );

  Map<PageHeadPart, Widget> _headParts({required bool isWide}) {
    final spec = widget.spec;
    final (:above, :staying, :below) = PageHeader(
      spec,
      isWide: isWide,
      bell: spec.showsBell ? PageFrameScope.bellOf(context) : null,
      onExit: _exit,
      keys: _headerKeys,
    ).parts;
    Widget linesOf(List<Widget> lines) =>
        Column(crossAxisAlignment: .stretch, children: lines);

    return {
      .above: linesOf(above),
      if (staying.isNotEmpty) .staying: linesOf(staying),
      .below: linesOf([...below, ?spec.headerEnd]),
      if (spec.slimHead case final slimHead? when !isWide)
        .slim: ValueListenableBuilder(
          valueListenable: _isSlim,
          // The focus must not go to what is not shown.
          builder: (_, isSlim, child) =>
              ExcludeFocus(excluding: !isSlim, child: child!),
          child: PageSlimHeadBar(
            slimHead,
            exit: spec.exit,
            onExit: _exit,
            refresh: spec.refreshPlace == .besideSelect ? spec.refresh : null,
            select: slimHead.select ?? spec.select,
          ),
        ),
    };
  }
}

/// Tells [sliver] by its [MediaQuery] that the page ends with [bottom] pixels
/// of room after it, so that one that fills the window leaves them free.
class _AbovePadding extends StatelessWidget {
  const _AbovePadding({required this.bottom, required this.sliver});

  final double bottom;
  final Widget sliver;

  @override
  Widget build(BuildContext context) => MediaQuery(
    data: MediaQuery.of(
      context,
    ).copyWith(padding: EdgeInsets.only(bottom: bottom)),
    child: sliver,
  );
}

/// Keeps what it builds clear of the padding of the window at its sides, and
/// gives the rest of that to [builder].
class _InsidePadding extends StatelessWidget {
  const _InsidePadding({required this.builder});

  final Widget Function(EdgeInsets padding) builder;

  @override
  Widget build(BuildContext context) {
    final padding = MediaQuery.paddingOf(context);
    return Padding(
      padding: EdgeInsets.only(left: padding.left, right: padding.right),
      child: MediaQuery.removePadding(
        context: context,
        removeLeft: true,
        removeTop: true,
        removeRight: true,
        removeBottom: true,
        child: builder(padding),
      ),
    );
  }
}
