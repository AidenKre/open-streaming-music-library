import 'dart:async';
import 'dart:math';

import 'package:flutter/widgets.dart';

import 'arrow_keys.dart';
import 'box.dart';
import 'button_face.dart';
import 'layout.dart';
import 'motion.dart';
import 'osml_theme.dart';
import 'pressable.dart';
import 'pressed_ground.dart';
import 'pressed_slab.dart';
import 'slab.dart';
import 'text_scale_cap.dart';
import 'tokens.dart';

/// One tab of a [TabStrip].
class StripTab<T extends Object> {
  const StripTab(this.value, {required this.label, this.count})
    : assert(label != '', 'A tab needs a label.');

  /// What [TabStrip.onChosen] reports for it. No two tabs of a strip have the
  /// same.
  final T value;

  /// 'Albums', in capitals on a framed strip.
  final String label;

  /// How many things there are on it, after the label: 'Albums (3)'. Null
  /// leaves it out.
  final int? count;
}

enum TabStripLook {
  /// Words in a line, the chosen one on a small slab that lies a little
  /// crooked.
  plain,

  /// A typed frame round each tab, the chosen one a slab as large as a frame.
  framed,
}

/// Tabs in a row, of which one is chosen: it stands on the printed slab.
///
/// It shows what [chosen] says, and a press only reports.
///
/// It is as wide as the room it is given, which has a limit, and scrolls
/// sideways where that is too little for the tabs. The [chosen] one is in view
/// from the first frame on. The strip scrolls to it again when another one
/// becomes chosen, and otherwise stays where the user left it. It scrolls no
/// further than it takes to have the tab in view with [margin] on both sides.
///
/// A tab is drawn 44 pixels high, in a target of 48 where the strip is given
/// that much:
///
/// - a plain one is as wide as its words and the room between two of them,
///   which is 22 pixels, 26 on a wide layout, and 16 where the strip would
///   have to scroll otherwise. The tabs touch. The words are in
///   [OsmlColor.textMuted], those with a count in [OsmlColor.text];
/// - a framed one has 7 pixels beside its label and is 6 from the next one, 4
///   where the strip would have to scroll otherwise. On a wide layout that is
///   17, 12 and 4. The words are in [OsmlColor.text].
///
/// Only at its left and right end does the strip cut what it shows: frames and
/// slabs reach a few pixels past its top and bottom, and take no room there.
/// Without tabs it has no height.
///
/// With the focus on a tab, the left and right arrow keys move it to the next
/// one and choose nothing; at both ends it stays. A tab that has the focus is
/// in view.
///
/// A screen reader finds tabs named by label and count, 'Albums 3', of which
/// one is selected, each with its place as the value: '2 of 4'.
class TabStrip<T extends Object> extends StatefulWidget {
  const TabStrip({
    super.key,
    required this.tabs,
    required this.chosen,
    this.look = TabStripLook.plain,
    required this.margin,
    required this.onChosen,
  });

  final List<StripTab<T>> tabs;

  /// The value of the chosen tab, null while none is.
  final T? chosen;

  final TabStripLook look;

  /// The room before the first tab and after the last one. It scrolls with
  /// them, so in a strip as wide as the page they run up to the edge of it.
  final double margin;

  /// Called with the value of another tab than the [chosen] one.
  final ValueChanged<T> onChosen;

  @override
  State<TabStrip<T>> createState() => _TabStripState<T>();
}

/// Where a tab stands in the row that scrolls.
typedef _Place = ({double left, double right});

/// The room at each side of the words of a tab, inside its target, and between
/// two targets.
typedef _Spacing = ({double side, double between});

extension on TabStripLook {
  /// The spacing of a strip that has room for it, and of one that would have to
  /// scroll then.
  ({_Spacing usual, _Spacing tight}) _spacingsIn(OsmlLayout layout) {
    switch (this) {
      case .plain:
        final side = layout.responsive<double>(compact: 11, wide: 13);
        return (usual: (side: side, between: 0), tight: (side: 8, between: 0));
      case .framed:
        final side = layout.responsive<double>(compact: 7, wide: 17);
        final between = layout.responsive<double>(compact: 6, wide: 12);
        return (
          usual: (side: side, between: between),
          tight: (side: side, between: 4),
        );
    }
  }

  String _wordsOf(StripTab<Object> tab) {
    final words = [
      tab.label,
      if (tab.count case final count?) '($count)',
    ].join(' ');
    return this == .framed ? words.toUpperCase() : words;
  }

  /// How the words of a tab are typed, equally wide whether it is chosen.
  TextStyle _styleIn(OsmlTokens osml, {required bool isChosen}) =>
      switch (this) {
        .plain =>
          osml
              .type(.body)
              .copyWith(
                fontSize: 15.03,
                fontWeight: isChosen ? FontWeight.w700 : const FontWeight(320),
              ),
        .framed => ButtonLettering.regular.styleIn(osml, isHeavy: isChosen),
      };
}

class _TabStripState<T extends Object> extends State<TabStrip<T>> {
  final _controller = _StripController();

  /// How wide the strip is.
  double _room = 0;
  List<_Place> _places = const [];

  @override
  void didUpdateWidget(TabStrip<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.chosen == oldWidget.chosen) return;
    // The tabs are not laid out yet.
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToChosen());
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  int get _chosenIndex =>
      widget.tabs.indexWhere((tab) => tab.value == widget.chosen);

  /// How far the strip is scrolled to have the tab at [index] in view with the
  /// margin on both sides, as near to [from] as that goes.
  double _offsetFor(int index, {required double from}) {
    final (:left, :right) = _places[index];
    final least = right + widget.margin - _room;
    final most = left - widget.margin;
    return min(max(from, least), most);
  }

  void _scrollToChosen() {
    if (!mounted || !_controller.hasClients || _chosenIndex < 0) return;
    final offset = _offsetFor(_chosenIndex, from: _controller.offset);
    if (offset == _controller.offset) return;
    if (!OsmlMotion.allowedOf(context)) return _controller.jumpTo(offset);
    unawaited(
      _controller.animateTo(
        offset,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOut,
      ),
    );
  }

  /// At once, for the next key may follow soon.
  void _showFocused(int index) =>
      _controller.jumpTo(_offsetFor(index, from: _controller.offset));

  @override
  Widget build(BuildContext context) {
    if (widget.tabs.isEmpty) return const SizedBox(width: double.infinity);
    return OsmlTextScaleCap(
      child: OsmlLayoutBuilder(
        builder: (_, layout) => LayoutBuilder(
          builder: (context, constraints) =>
              _buildStrip(context, layout, constraints.maxWidth),
        ),
      ),
    );
  }

  Widget _buildStrip(BuildContext context, OsmlLayout layout, double room) {
    final spacing = _layOutTabs(context, layout, room);
    final chosen = _chosenIndex;
    _controller.start = chosen < 0 ? 0 : _offsetFor(chosen, from: 0);

    return SizedBox(
      width: room,
      child: ClipRect(
        clipper: const _CutAtEnds(),
        child: ScrollConfiguration(
          behavior: ScrollConfiguration.of(
            context,
          ).copyWith(scrollbars: false, overscroll: false),
          child: SingleChildScrollView(
            controller: _controller,
            scrollDirection: Axis.horizontal,
            padding: EdgeInsets.symmetric(horizontal: widget.margin),
            clipBehavior: Clip.none,
            child: ArrowKeys(
              axis: Axis.horizontal,
              child: Semantics(
                role: .tabBar,
                container: true,
                explicitChildNodes: true,
                child: Row(
                  spacing: spacing.between,
                  children: [
                    for (final (index, tab) in widget.tabs.indexed)
                      _buildTab(index, tab, spacing, isChosen: index == chosen),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Sets where the tabs stand in a strip as wide as [room], and returns the
  /// spacing they have there.
  _Spacing _layOutTabs(BuildContext context, OsmlLayout layout, double room) {
    final (:usual, :tight) = widget.look._spacingsIn(layout);
    final widths = [for (final tab in widget.tabs) _wordsWidth(context, tab)];

    List<_Place> placesWith(_Spacing spacing) {
      final places = <_Place>[];
      var left = widget.margin;
      for (final width in widths) {
        final right = left + width + 2 * spacing.side;
        places.add((left: left, right: right));
        left = right + spacing.between;
      }
      return places;
    }

    _room = room;
    _places = placesWith(usual);
    if (_places.last.right + widget.margin <= room) return usual;
    _places = placesWith(tight);
    return tight;
  }

  double _wordsWidth(BuildContext context, StripTab<T> tab) {
    final painter = TextPainter(
      text: TextSpan(
        text: widget.look._wordsOf(tab),
        style: widget.look._styleIn(context.osml, isChosen: false),
      ),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    // The width of the painter itself is rounded up to whole pixels.
    final width = painter.computeLineMetrics().single.width;
    painter.dispose();
    return width;
  }

  Widget _buildTab(
    int index,
    StripTab<T> tab,
    _Spacing spacing, {
    required bool isChosen,
  }) {
    final (:left, :right) = _places[index];
    final width = right - left;
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      includeSemantics: false,
      onFocusChange: (hasFocus) {
        if (hasFocus) _showFocused(index);
      },
      child: SizedBox(
        width: width,
        child: Pressable(
          onTap: () {
            if (!isChosen) widget.onChosen(tab.value);
          },
          builder: (_, states) => Semantics(
            role: .tab,
            selected: isChosen,
            label: [tab.label, ?tab.count].join(' '),
            value: '${index + 1} of ${widget.tabs.length}',
            excludeSemantics: true,
            child: SizedBox(
              height: 44,
              child: _TabFace(
                words: widget.look._wordsOf(tab),
                look: widget.look,
                ink: switch (widget.look) {
                  _ when isChosen => .textInverse,
                  .plain when tab.count == null => .textMuted,
                  _ => .text,
                },
                isChosen: isChosen,
                isPressed: states.contains(WidgetState.pressed),
                width: width,
                side: spacing.side,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Begins at [start] each time there are tabs to show.
class _StripController extends ScrollController {
  _StripController() : super(keepScrollOffset: false);

  double start = 0;

  @override
  double get initialScrollOffset => start;
}

/// Cuts at the left and right end, and leaves room above and below for what
/// reaches past a tab.
class _CutAtEnds extends CustomClipper<Rect> {
  const _CutAtEnds();

  @override
  Rect getClip(Size size) =>
      const EdgeInsets.symmetric(vertical: 20).inflateRect(Offset.zero & size);

  @override
  bool shouldReclip(_CutAtEnds oldClipper) => false;
}

/// The words of a tab on what they stand on.
class _TabFace extends StatelessWidget {
  const _TabFace({
    required this.words,
    required this.look,
    required this.ink,
    required this.isChosen,
    required this.isPressed,
    required this.width,
    required this.side,
  });

  final String words;
  final TabStripLook look;
  final OsmlColor ink;
  final bool isChosen;
  final bool isPressed;
  final double width;

  /// The room at each side of [words] in it.
  final double side;

  @override
  Widget build(BuildContext context) => switch (look) {
    .plain => _plain(context),
    .framed => _framed(context),
  };

  Widget _plain(BuildContext context) {
    final typed = Padding(
      padding: const EdgeInsets.only(bottom: 1),
      child: Center(child: _type(context)),
    );
    return PressedGround(
      isPressed: isPressed,
      child: Padding(
        // Slab and words stand a little below the middle.
        padding: const EdgeInsets.only(top: 4),
        child: isChosen
            ? Center(
                child: Transform.rotate(
                  angle: -1.5 * pi / 180,
                  child: SizedBox(
                    width: width - 2 * side + 16,
                    height: 26 * textScaleOf(context),
                    child: Slab(nearSecondPrint: true, seed: 13, child: typed),
                  ),
                ),
              )
            : typed,
      ),
    );
  }

  Widget _framed(BuildContext context) {
    final typed = Center(child: _type(context));
    final seed = words.length + width.round();
    return isChosen
        ? PressedSlab(isPressed: isPressed, seed: seed, child: typed)
        : Box(
            seed: seed,
            child: PressedGround(isPressed: isPressed, child: typed),
          );
  }

  Widget _type(BuildContext context) {
    final osml = context.osml;
    final style = look
        ._styleIn(osml, isChosen: isChosen)
        .copyWith(color: osml.color(ink));
    return isChosen
        ? SlabLabel(words, style: style)
        : Text(words, style: style);
  }
}
