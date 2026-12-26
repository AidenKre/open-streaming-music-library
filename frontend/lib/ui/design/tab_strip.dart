import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'arrow_keys.dart';
import 'box.dart';
import 'button.dart';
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
import 'typed_width.dart';

// The measures here are from the approved drawing: see tokens.dart.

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

  /// Smaller words in a line, for the parts of one page.
  small,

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
/// becomes chosen, and when the tabs get other places or the strip another
/// width while it is in view. Otherwise the strip stays where the user left it.
/// It scrolls no further than it takes to have the tab in view with [margin] on
/// both sides.
///
/// A tab is drawn 44 pixels high, in a target of 48 where the strip is given
/// that much:
///
/// - a plain one is as wide as its words and the room between two of them,
///   which is 22 pixels, on a wide layout 26, or 30 in a strip with a count,
///   and 16 where the strip would have to scroll otherwise. The tabs touch.
///   The words are in [OsmlColor.textMuted], those with a count in
///   [OsmlColor.text];
/// - a small one is as wide as its words and 22 pixels, always. The tabs touch,
///   and the words are in [OsmlColor.text];
/// - a framed one has 7 pixels beside its label and is 6 from the next one, 4
///   where the strip would have to scroll otherwise. On a wide layout that is
///   17, 12 and 4. The words are in [OsmlColor.text].
///
/// A framed strip that [isRoomy] has the room of a wide layout on every
/// layout, as a filter of a page does.
///
/// Only at its left and right end does the strip cut what it shows: frames and
/// slabs reach a few pixels past its top and bottom, and take no room there.
/// Without tabs it has no height.
///
/// With the focus on a tab, the left and right arrow keys move it to the next
/// one and choose nothing; at both ends it stays. A tab that gets the focus is
/// brought into view.
///
/// A screen reader finds tabs named by label and count, 'Albums 3', of which
/// one is selected, each with its place as the value: '2 of 4'.
class TabStrip<T extends Object> extends StatefulWidget {
  const TabStrip({
    super.key,
    required this.tabs,
    required this.chosen,
    this.look = TabStripLook.plain,
    this.isRoomy = false,
    required this.margin,
    required this.onChosen,
  });

  final List<StripTab<T>> tabs;

  /// The value of the chosen tab, null while none is.
  final T? chosen;

  final TabStripLook look;

  final bool isRoomy;

  /// The room before the first tab and after the last one. It scrolls with
  /// them, so in a strip as wide as the page they run up to the edge of it.
  ///
  /// This is the room in a strip without counts that need not scroll. Where a
  /// plain strip has less or more room between its words, the margin makes up
  /// for it, so that the first word stays at its place.
  final double margin;

  /// Called with the value of another tab than the [chosen] one.
  final ValueChanged<T> onChosen;

  /// The least width in which the strip has its usual room between the words
  /// and need not scroll. The text scale of [context] is taken as it is, so it
  /// has to be capped as that of the strip.
  double widthAt(BuildContext context, OsmlLayout layout) {
    if (tabs.isEmpty) return 0;
    final spacings = _spacingsIn(layout);
    return _placed(_wordWidths(context), spacings, spacings.usual).width;
  }

  _Spacings _spacingsIn(OsmlLayout layout) => look._spacingsIn(
    layout,
    hasCounts: tabs.any((tab) => tab.count != null),
    isRoomy: isRoomy,
  );

  List<double> _wordWidths(BuildContext context) => [
    for (final tab in tabs)
      typedWidth(
        context,
        TextSpan(
          text: look._wordsOf(tab),
          style: look._styleIn(context.osml, isChosen: false),
        ),
      ),
  ];

  /// Where tabs with words as wide as [wordWidths] stand with [spacing], one of
  /// [spacings].
  _PlacedTabs _placed(
    List<double> wordWidths,
    _Spacings spacings,
    _Spacing spacing,
  ) {
    final beside = max(0.0, margin + spacings.wordsAfterMargin - spacing.side);
    final places = <_Place>[];
    var left = beside;
    for (final width in wordWidths) {
      final right = left + width + 2 * spacing.side;
      places.add((left: left, right: right));
      left = right + spacing.between;
    }
    return (margin: beside, places: places, width: places.last.right + beside);
  }

  @override
  State<TabStrip<T>> createState() => _TabStripState<T>();
}

/// Where a tab stands in the row that scrolls.
typedef _Place = ({double left, double right});

/// The tabs with the room before the first and after the last one, and how wide
/// all of it is.
typedef _PlacedTabs = ({double margin, List<_Place> places, double width});

/// The room at each side of the words of a tab, inside its target, and between
/// two targets.
typedef _Spacing = ({double side, double between});

typedef _Spacings = ({double wordsAfterMargin, _Spacing usual, _Spacing tight});

extension on TabStripLook {
  /// The spacing of a strip that has room for it, and of one that would have to
  /// scroll then. In both the words of the first tab begin `wordsAfterMargin`
  /// pixels after [TabStrip.margin].
  _Spacings _spacingsIn(
    OsmlLayout layout, {
    required bool hasCounts,
    required bool isRoomy,
  }) {
    switch (this) {
      case .plain:
        final side = layout.responsive<double>(compact: 11, wide: 13);
        final usual = hasCounts && layout.atLeast(.wide) ? 15.0 : side;
        return (
          wordsAfterMargin: side,
          usual: (side: usual, between: 0),
          tight: (side: 8, between: 0),
        );
      case .small:
        const spacing = (side: 11.0, between: 0.0);
        return (wordsAfterMargin: 11, usual: spacing, tight: spacing);
      case .framed:
        final isWide = isRoomy || layout.atLeast(.wide);
        final side = isWide ? 17.0 : 7.0;
        final between = isWide ? 12.0 : 6.0;
        return (
          wordsAfterMargin: side,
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
    return switch (this) {
      .plain || .small => words,
      .framed => words.toUpperCase(),
    };
  }

  OsmlColor _inkOf(StripTab<Object> tab, {required bool isChosen}) {
    if (isChosen) return .textInverse;
    return switch (this) {
      .plain => tab.count == null ? .textMuted : .text,
      .small || .framed => .text,
    };
  }

  /// How the words of a tab are typed, equally wide whether it is chosen.
  TextStyle _styleIn(OsmlTokens osml, {required bool isChosen}) =>
      switch (this) {
        .plain =>
          osml
              .type(.body)
              .copyWith(
                fontSize: osml.typeSize(.tab),
                fontWeight: isChosen ? FontWeight.w700 : OsmlWeight.quiet,
              ),
        .small =>
          osml
              .type(.body)
              .copyWith(
                fontSize: osml.typeSize(.small),
                fontWeight: isChosen ? FontWeight.w700 : FontWeight.w400,
              ),
        .framed => ButtonLettering.regular.styleIn(osml, isHeavy: isChosen),
      };
}

class _TabStripState<T extends Object> extends State<TabStrip<T>> {
  final _controller = _StripController();

  /// How wide the strip is.
  double _room = 0;

  /// The room before the first tab and after the last one.
  double _margin = 0;

  List<_Place> _places = const [];
  _Place? _chosenPlace;

  /// Where a glide that is under way ends, null while there is none.
  double? _glideEnd;

  @override
  void didUpdateWidget(TabStrip<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.chosen == oldWidget.chosen) return;
    // The tabs are not laid out yet.
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _scrollToChosen(glides: true),
    );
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
    final least = right + _margin - _room;
    final most = left - _margin;
    return min(max(from, least), most);
  }

  /// Whether the chosen tab is in view as the strip was last laid out, or will
  /// be at the end of a glide. Half a pixel out of view does not count.
  bool get _isChosenInView {
    final place = _chosenPlace;
    if (place == null || !_controller.hasClients) return false;
    final offset = _glideEnd ?? _controller.offset;
    return place.left > offset - 0.5 && place.right < offset + _room + 0.5;
  }

  void _scrollToChosen({required bool glides}) {
    if (!mounted || !_controller.hasClients || _chosenIndex < 0) return;
    final offset = _offsetFor(_chosenIndex, from: _controller.offset);
    final isThere = offset == _controller.offset;
    if (isThere && _glideEnd == null) return;
    // Where the tab stands well already, this ends a glide to another one.
    if (isThere || !glides || !OsmlMotion.allowedOf(context)) {
      return _controller.jumpTo(offset);
    }
    if (offset != _glideEnd) unawaited(_glideTo(offset));
  }

  Future<void> _glideTo(double offset) async {
    _glideEnd = offset;
    // Returns too when something else moves the strip.
    await _controller.animateTo(
      offset,
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOut,
    );
    if (_glideEnd == offset) _glideEnd = null;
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
    final spacing = _layOutInView(context, layout, room);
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
            padding: EdgeInsets.symmetric(horizontal: _margin),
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

  /// Lays the tabs out as [_layOutTabs] does. Where that changes something, a
  /// chosen tab that was in view is brought back there after the frame: at
  /// once, as the tabs moved, or in the glide that is under way to it.
  _Spacing _layOutInView(BuildContext context, OsmlLayout layout, double room) {
    final wasInView = _isChosenInView;
    final (roomBefore, placesBefore) = (_room, _places);
    final spacing = _layOutTabs(context, layout, room);
    final chosen = _chosenIndex;
    _chosenPlace = chosen < 0 ? null : _places[chosen];
    if (wasInView &&
        (room != roomBefore || !listEquals(_places, placesBefore))) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _scrollToChosen(glides: _glideEnd != null),
      );
    }
    return spacing;
  }

  /// Sets where the tabs stand in a strip as wide as [room] and the margin
  /// beside them, and returns the spacing they have there.
  _Spacing _layOutTabs(BuildContext context, OsmlLayout layout, double room) {
    final spacings = widget._spacingsIn(layout);
    final wordWidths = widget._wordWidths(context);
    var spacing = spacings.usual;
    var placed = widget._placed(wordWidths, spacings, spacing);
    if (placed.width > room) {
      spacing = spacings.tight;
      placed = widget._placed(wordWidths, spacings, spacing);
    }
    _room = room;
    _margin = placed.margin;
    _places = placed.places;
    return spacing;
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
              height: Button.leastSize.height,
              child: _TabFace(
                words: widget.look._wordsOf(tab),
                look: widget.look,
                ink: widget.look._inkOf(tab, isChosen: isChosen),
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
    .plain => _onSmallSlab(
      context,
      below: 4,
      slabHeight: 26,
      slabInk: .first,
      seed: 13,
    ),
    .small => _onSmallSlab(
      context,
      below: 2,
      slabHeight: 30,
      slabInk: .second,
      seed: 9,
    ),
    .framed => _framed(context),
  };

  /// Slab and words stand a little below the middle, by half of [below].
  Widget _onSmallSlab(
    BuildContext context, {
    required double below,
    required double slabHeight,
    required SlabInk slabInk,
    required int seed,
  }) {
    final typed = Padding(
      padding: const EdgeInsets.only(bottom: 1),
      child: Center(child: _type(context)),
    );
    return PressedGround(
      isPressed: isPressed,
      child: Padding(
        padding: EdgeInsets.only(top: below),
        child: isChosen
            ? Center(
                child: SlabTurn(
                  child: SizedBox(
                    width: width - 2 * side + 16,
                    height: slabHeight * textScaleOf(context),
                    child: Slab(
                      ink: slabInk,
                      nearSecondPrint: true,
                      seed: seed,
                      child: typed,
                    ),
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
