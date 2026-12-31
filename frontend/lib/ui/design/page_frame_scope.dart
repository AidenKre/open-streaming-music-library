import 'package:flutter/widgets.dart';

import 'panel_area.dart';

/// What the frame of the app offers the page below it. Every part is optional.
/// A scope inside another adds to it: a part that it leaves null is that of
/// the next scope above.
class PageFrameScope extends StatelessWidget {
  const PageFrameScope({
    super.key,
    this.place,
    this.isInView,
    this.startOffset,
    this.startListValue,
    this.onOffset,
    this.onListValue,
    this.toTopCount,
    this.bell,
    this.panelArea,
    this.showsScrollbar,
    required this.child,
  });

  final BottomSlotPlace? place;

  /// Whether the page is the one that the frame shows, also under a panel.
  final bool? isInView;

  /// The scroll offset at which the page starts.
  final double? startOffset;

  /// What the page's list showed at [startOffset]. That is not the place of a
  /// page whose list shows something else.
  final Object? startListValue;

  /// Is told the page's scroll offset; see [reportOffset].
  final ValueChanged<double>? onOffset;

  /// Is told what the page's list shows, right before each [onOffset].
  final ValueChanged<Object?>? onListValue;

  /// The page goes to its top each time this rises.
  final int? toTopCount;

  /// The frame's bell, for the first line of the page.
  final Widget? bell;

  /// Where the panels that the page opens enter themselves.
  final PanelArea? panelArea;

  /// Whether the scrollbar of the page shows before a pointer has been over it.
  final bool? showsScrollbar;

  final Widget child;

  /// The place for the page's bottom slot, or null when the frame has none.
  /// [context] rebuilds when it is another place, not when its content changes.
  static BottomSlotPlace? placeOf(BuildContext context) =>
      _PageFrame.of(context, _Part.place)?.place;

  /// The [isInView], or true; [context] rebuilds when it changes.
  static bool isInViewOf(BuildContext context) => _isInViewOf(context) ?? true;

  static bool? _isInViewOf(BuildContext context) =>
      _PageFrame.of(context, _Part.isInView)?.isInView;

  /// The [startOffset], or null; [context] rebuilds when it changes.
  static double? startOffsetOf(BuildContext context) =>
      _PageFrame.of(context, _Part.startOffset)?.startOffset;

  /// The [startListValue], or null; [context] rebuilds when it changes.
  static Object? startListValueOf(BuildContext context) =>
      _PageFrame.of(context, _Part.startListValue)?.startListValue;

  /// The [toTopCount], or null; [context] rebuilds when it changes.
  static int? toTopCountOf(BuildContext context) =>
      _PageFrame.of(context, _Part.toTopCount)?.toTopCount;

  /// The [bell], or null; [context] rebuilds when it changes.
  static Widget? bellOf(BuildContext context) =>
      _PageFrame.of(context, _Part.bell)?.bell;

  /// The [panelArea], or a new one when there is none, which no frame owns.
  /// [context] rebuilds when it is another area.
  static PanelArea panelAreaOf(BuildContext context) =>
      _panelAreaOf(context) ?? PanelArea();

  static PanelArea? _panelAreaOf(BuildContext context) =>
      _PageFrame.of(context, _Part.panelArea)?.panelArea;

  /// The [showsScrollbar], or false; [context] rebuilds when it changes.
  static bool showsScrollbarOf(BuildContext context) =>
      _showsScrollbarOf(context) ?? false;

  static bool? _showsScrollbarOf(BuildContext context) =>
      _PageFrame.of(context, _Part.showsScrollbar)?.showsScrollbar;

  /// Tells [listValue] and [offset] to the [onListValue] and the [onOffset]
  /// there are now, if any. [context] does not rebuild when those change.
  static void reportOffset(
    BuildContext context,
    double offset, {
    Object? listValue,
  }) {
    final frame = context.getInheritedWidgetOfExactType<_PageFrame>();
    frame?.onListValue?.call(listValue);
    frame?.onOffset?.call(offset);
  }

  @override
  Widget build(BuildContext context) => _PageFrame(
    place: place ?? placeOf(context),
    isInView: isInView ?? _isInViewOf(context),
    startOffset: startOffset ?? startOffsetOf(context),
    startListValue: startListValue ?? startListValueOf(context),
    onOffset: onOffset ?? _PageFrame.of(context, _Part.onOffset)?.onOffset,
    onListValue:
        onListValue ?? _PageFrame.of(context, _Part.onListValue)?.onListValue,
    toTopCount: toTopCount ?? toTopCountOf(context),
    bell: bell ?? bellOf(context),
    panelArea: panelArea ?? _panelAreaOf(context),
    showsScrollbar: showsScrollbar ?? _showsScrollbarOf(context),
    child: child,
  );
}

enum _Part {
  place,
  isInView,
  startOffset,
  startListValue,
  onOffset,
  onListValue,
  toTopCount,
  bell,
  panelArea,
  showsScrollbar,
}

/// The parts of a [PageFrameScope], with those of the scopes above filled in.
class _PageFrame extends InheritedModel<_Part> {
  const _PageFrame({
    required this.place,
    required this.isInView,
    required this.startOffset,
    required this.startListValue,
    required this.onOffset,
    required this.onListValue,
    required this.toTopCount,
    required this.bell,
    required this.panelArea,
    required this.showsScrollbar,
    required super.child,
  });

  final BottomSlotPlace? place;
  final bool? isInView;
  final double? startOffset;
  final Object? startListValue;
  final ValueChanged<double>? onOffset;
  final ValueChanged<Object?>? onListValue;
  final int? toTopCount;
  final Widget? bell;
  final PanelArea? panelArea;
  final bool? showsScrollbar;

  /// The nearest one; [context] rebuilds when its [part] changes.
  ///
  /// Unlike [InheritedModel.inheritFrom] this also notes a [context] that finds
  /// none, so that it reads again when it moves below one.
  static _PageFrame? of(BuildContext context, _Part part) =>
      context.dependOnInheritedWidgetOfExactType<_PageFrame>(aspect: part);

  Object? _valueOf(_Part part) => switch (part) {
    _Part.place => place,
    _Part.isInView => isInView,
    _Part.startOffset => startOffset,
    _Part.startListValue => startListValue,
    _Part.onOffset => onOffset,
    _Part.onListValue => onListValue,
    _Part.toTopCount => toTopCount,
    _Part.bell => bell,
    _Part.panelArea => panelArea,
    _Part.showsScrollbar => showsScrollbar,
  };

  @override
  bool updateShouldNotify(_PageFrame oldWidget) =>
      updateShouldNotifyDependent(oldWidget, _Part.values.toSet());

  @override
  bool updateShouldNotifyDependent(
    _PageFrame oldWidget,
    Set<_Part> dependencies,
  ) => dependencies.any((part) => _valueOf(part) != oldWidget._valueOf(part));
}

/// Where the frame shows the bottom slot of a page. The frame keeps one, gives
/// it to its [PageFrameScope] and shows it with a [BottomSlotView].
///
/// It holds one widget at a time: that of the page in view. Where several are,
/// it is that of the last one that gave one and, when that page takes it back
/// or goes, that of the one before.
class BottomSlotPlace {
  /// What the pages gave, in the order of their turns.
  final _slots = <_PageBottomSlotState, Widget>{};

  /// The pages that are out of the tree. One that only moves is back in the
  /// same frame, and then has the turn it had.
  final _away = <_PageBottomSlotState>{};

  final _shown = ValueNotifier<_ShownSlot?>(null);

  void _give(_PageBottomSlotState page, Widget? slot) {
    if (slot == null) {
      _slots.remove(page);
    } else {
      _slots[page] = slot;
    }
    _updateShown();
  }

  void _leave(_PageBottomSlotState page) {
    _away.add(page);
    _updateShown();
  }

  void _comeBack(_PageBottomSlotState page) {
    _away.remove(page);
    _updateShown();
  }

  void _forget(_PageBottomSlotState page) {
    _slots.remove(page);
    _away.remove(page);
    _updateShown();
  }

  void _updateShown() {
    _shown.value = [
      for (final MapEntry(key: page, value: slot) in _slots.entries)
        if (!_away.contains(page)) (page: page, slot: slot),
    ].lastOrNull;
  }
}

typedef _ShownSlot = ({_PageBottomSlotState page, Widget slot});

/// Shows what [place] holds, or [empty]. A change is shown in the frame in
/// which the page makes it.
class BottomSlotView extends StatefulWidget {
  const BottomSlotView({
    super.key,
    required this.place,
    this.empty = const SizedBox.shrink(),
  });

  final BottomSlotPlace place;
  final Widget empty;

  @override
  State<BottomSlotView> createState() => _BottomSlotViewState();
}

class _BottomSlotViewState extends State<BottomSlotView> {
  /// The [LayoutBuilder], once it has built.
  Element? _content;

  @override
  void initState() {
    super.initState();
    widget.place._shown.addListener(_rebuildContent);
  }

  @override
  void didUpdateWidget(BottomSlotView oldWidget) {
    super.didUpdateWidget(oldWidget);
    oldWidget.place._shown.removeListener(_rebuildContent);
    widget.place._shown.addListener(_rebuildContent);
  }

  @override
  void dispose() {
    widget.place._shown.removeListener(_rebuildContent);
    super.dispose();
  }

  void _rebuildContent() => _content?.markNeedsBuild();

  /// Pages give and leave while the tree builds, when this may be built
  /// already and [setState] is refused. A [LayoutBuilder] builds in the layout
  /// that follows in the same frame, and can be marked until then.
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, _) {
      _content = context as Element;
      final shown = widget.place._shown.value;
      if (shown == null) return widget.empty;
      return KeyedSubtree(key: ObjectKey(shown.page), child: shown.slot);
    },
  );
}

/// Shows [child], and holds [slot] in the [PageFrameScope.place] above for as
/// long as this is in the tree and [PageFrameScope.isInView]. Without a place
/// [slot] is not shown.
///
/// [slot] is built below the [BottomSlotView]: it finds the inherited widgets
/// of the frame, not those of the page. A new [slot] takes the turn of the one
/// before; one given after null comes last.
///
/// A [LayoutBuilder] around this must be around the [BottomSlotView] too.
/// Otherwise the page is built when that view may already be laid out, and the
/// view throws in debug.
class PageBottomSlot extends StatefulWidget {
  const PageBottomSlot({super.key, required this.slot, required this.child});

  final Widget? slot;
  final Widget child;

  @override
  State<PageBottomSlot> createState() => _PageBottomSlotState();
}

class _PageBottomSlotState extends State<PageBottomSlot> {
  BottomSlotPlace? _place;
  bool _isInView = true;

  void _give() => _place?._give(this, _isInView ? widget.slot : null);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _isInView = PageFrameScope.isInViewOf(context);
    final place = PageFrameScope.placeOf(context);
    if (place != _place) _place?._forget(this);
    _place = place;
    _give();
  }

  @override
  void didUpdateWidget(PageBottomSlot oldWidget) {
    super.didUpdateWidget(oldWidget);
    _give();
  }

  // [dispose] comes after the frame is drawn, this before.
  @override
  void deactivate() {
    _place?._leave(this);
    super.deactivate();
  }

  @override
  void activate() {
    super.activate();
    _place?._comeBack(this);
  }

  @override
  void dispose() {
    _place?._forget(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
