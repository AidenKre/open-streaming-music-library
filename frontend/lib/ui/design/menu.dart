import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'anchored_route.dart';
import 'box.dart';
import 'loose_paper.dart';
import 'menu_line.dart';
import 'osml_theme.dart';
import 'page_frame_scope.dart';
import 'panel_area.dart';
import 'paper_grain.dart';
import 'pressable.dart';
import 'pressed_ground.dart';
import 'rule.dart';
import 'scrolling_content.dart';
import 'sheet.dart';
import 'sign.dart';
import 'slab.dart';
import 'spaced_capitals.dart';
import 'text_scale_cap.dart';
import 'tokens.dart';

/// One entry in the list of a [Menu].
sealed class MenuItem {
  const MenuItem();
}

/// What the menu is about, at its head, with a line below it. It takes no
/// press.
final class MenuHeader extends MenuItem {
  const MenuHeader({this.cover, required this.title, this.subtitle});

  /// Gets a square of 44 pixels before the words. A round picture brings its
  /// own shape.
  final Widget? cover;

  /// This and [subtitle] have one line each, which ends in an ellipsis where it
  /// is too long.
  final String title;
  final String? subtitle;
}

/// What the choices below it are for, in small capitals in
/// [OsmlColor.secondInk]: 'Sort by'.
final class MenuCaption extends MenuItem {
  const MenuCaption(this.words);

  final String words;
}

/// Does one thing, in a typed frame: 'Go to artist'.
///
/// One that is off has its words and its sign in [OsmlColor.textDisabled]. It
/// takes no press and no focus, and a screen reader finds a disabled button
/// that says [label] and [disabledBecause].
final class MenuAction extends MenuItem {
  const MenuAction({
    required this.sign,
    required this.label,
    this.isDestructive = false,
    this.enabled = true,
    this.disabledBecause,
    required this.onTap,
  }) : assert(label != '', 'An action needs a label.'),
       assert(disabledBecause != '', 'An action that is off says why.');

  /// Before [label], in [OsmlColor.firstInk].
  final OsmlSign sign;
  final String label;

  /// Whether it takes something away for good: frame, sign and label are then
  /// in [OsmlColor.error].
  final bool isDestructive;

  /// Whether it can be pressed.
  final bool enabled;

  /// Why it cannot be pressed, a sentence in a line below [label]; null while
  /// it can, or when that is not known. An action with a reason is off, also
  /// when it is [enabled].
  final String? disabledBecause;

  /// Called once the menu is closing, so that it may open a panel or another
  /// menu.
  final VoidCallback onTap;

  bool get _isOn => enabled && disabledBecause == null;
}

/// Two actions side by side in one row, each in a frame and pressed on its own:
/// '+ Queue' and 'Play next'.
final class MenuSplit extends MenuItem {
  const MenuSplit(this.left, this.right);

  final MenuAction left;
  final MenuAction right;
}

/// One of several choices, without a frame. The chosen one has a tick and
/// stands on a [Slab].
///
/// A screen reader finds a button that is checked or not.
final class MenuChoice extends MenuItem {
  const MenuChoice({
    required this.label,
    required this.isChosen,
    required this.onTap,
  }) : assert(label != '', 'A choice needs a label.');

  final String label;
  final bool isChosen;

  /// Called as [MenuAction.onTap] is. A press on the chosen one closes the menu
  /// and calls nothing.
  final VoidCallback onTap;
}

/// A typed line between the items above and below it.
final class MenuSeparator extends MenuItem {
  const MenuSeparator();
}

/// The rows of a menu, for a [Sheet] from the bottom; a [Menu] has them on a
/// paper of its own. A row is 44 pixels high, and higher where its words need
/// more lines.
///
/// A press on an item closes the route it is in and then calls the item, once,
/// however often it is pressed. One on an item that is off does nothing.
///
/// Nothing has the focus until a key is used. The arrow down goes to the first
/// row and on from row to row, the arrow up to the last row and back. Both
/// leave out what cannot be pressed and go round at the ends. In a [MenuSplit]
/// they come to the left action, or to the right one when the left one is off;
/// the arrows right and left go from one to the other. The row with the focus
/// is scrolled into view.
class MenuItems extends StatelessWidget {
  const MenuItems(this.items, {super.key});

  final List<MenuItem> items;

  @override
  Widget build(BuildContext context) => _Rows(items, _Margins.inSheet);
}

enum MenuWidth {
  /// For a few choices. It grows with the text of the system, so that they
  /// stay on one line.
  narrow(240),
  regular(330);

  const MenuWidth(this._pixels);

  final double _pixels;

  double _at(BuildContext context) {
    switch (this) {
      case narrow:
        final size = context.osml.type(.body).fontSize!;
        final scaled = MediaQuery.textScalerOf(context).scale(size);
        return _pixels * math.max(1, scaled / size);
      case regular:
        return _pixels;
    }
  }
}

double _roomBelow(MenuItem? last) => switch (last) {
  MenuChoice() => 6,
  null ||
  MenuHeader() ||
  MenuCaption() ||
  MenuAction() ||
  MenuSplit() ||
  MenuSeparator() => 8,
};

/// A menu that [showMenu] places: [items] on a piece of paper with a typed
/// frame, a [PaperGrain], a soft shadow, and a hatched print in the first ink
/// that shows 6 pixels past its right and its bottom edge.
///
/// It is as high as its rows. Where the window has less room, it scrolls. Its
/// box is that of the paper.
class Menu extends StatelessWidget {
  const Menu({
    super.key,
    required this.name,
    this.width = MenuWidth.regular,
    required this.items,
  });

  /// What a screen reader says when the menu opens. It is not drawn.
  final String name;

  /// In a window with less room the menu is as wide as that allows.
  final MenuWidth width;

  final List<MenuItem> items;

  @override
  Widget build(BuildContext context) => Semantics(
    scopesRoute: true,
    namesRoute: true,
    explicitChildNodes: true,
    label: name,
    child: SizedBox(
      width: width._at(context),
      child: LoosePaper(
        lift: const (drop: 6, blur: 16, slip: 6),
        frameInk: context.osml.color(.borderStrong),
        seed: 57,
        child: PaperGrain(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: _frameRoom),
            child: ScrollingContent(
              padding: EdgeInsets.only(
                top: 12 - _frameRoom,
                bottom: _roomBelow(items.lastOrNull) - _frameRoom,
              ),
              child: _Rows(items, _Margins.inMenu),
            ),
          ),
        ),
      ),
    ),
  );

  /// How far the marks of the frame reach into the paper. Rows that scroll go
  /// out of sight there.
  static const _frameRoom = 4.0;
}

/// Opens the [Menu] that [builder] makes at [anchor], a rectangle of the
/// window: that of the button or row it belongs to, or a point. The answer
/// comes when the menu closes, whatever closed it.
///
/// The menu stands 4 pixels below [anchor], its left edge in line with that of
/// the anchor. Where there is no room below it stands 4 pixels above, and where
/// there is none either, as low as it can. It is always wholly on the screen, 8
/// pixels from the edges of the window, its safe area and the on-screen
/// keyboard.
///
/// It is a route of the root navigator without a scrim, and is in the
/// [PanelArea] of the page that [context] is in for as long as it is open; the
/// page is not blurred and the player not covered. [builder] may build it anew
/// while it is open.
///
/// Back, Escape, any press outside, the dismiss of a screen reader and
/// [PanelArea.close] close it, and so does the page when it scrolls: a wheel, a
/// trackpad or a finger outside the menu, or the scroll view around [context]
/// moving by itself. Such a press reaches nothing on the page, nor does one on
/// a menu that is closing. The menu goes with the page too, when the frame or
/// the route that [context] is in leaves. In all these cases no item is called.
///
/// The keyboard focus stays in the menu, and goes back to where it was.
Future<void> showMenu(
  BuildContext context, {
  required Rect anchor,
  required WidgetBuilder builder,
}) => AnchoredRoute(
  area: PageFrameScope.panelAreaOf(context),
  anchor: anchor,
  builder: builder,
).openFrom(context);

/// Where the part of [context] stands on the screen, for the anchor of the menu
/// that a press on it opens.
Rect menuAnchorOf(BuildContext context) {
  final box = context.findRenderObject()! as RenderBox;
  return box.localToGlobal(Offset.zero) & box.size;
}

/// How far the rows stand from the sides of the paper, by what they are.
class _Margins {
  const _Margins({
    required this.frames,
    required this.choices,
    required this.words,
    required this.rules,
    this.bottom = 0,
  });

  static const inMenu = _Margins(
    frames: EdgeInsets.only(left: 16, right: 12),
    choices: 8,
    words: 18,
    rules: EdgeInsets.symmetric(horizontal: 12),
  );
  static const inSheet = _Margins(
    frames: EdgeInsets.symmetric(horizontal: 18),
    choices: 10,
    words: 20,
    rules: EdgeInsets.only(left: 16, right: 18),
    bottom: 14,
  );

  final EdgeInsets frames;
  final double choices;
  final double words;
  final EdgeInsets rules;

  /// Below the last row.
  final double bottom;
}

/// The rows of [items] below each other, and the arrow keys that go from one to
/// the next.
class _Rows extends StatefulWidget {
  const _Rows(this.items, this.margins);

  final List<MenuItem> items;
  final _Margins margins;

  @override
  State<_Rows> createState() => _RowsState();
}

class _RowsState extends State<_Rows> {
  /// Has the focus while no item has it, so that the arrows are heard.
  final _noItem = FocusNode(skipTraversal: true);

  /// One around each row that there is or was, by the key of its item. They
  /// never have the focus themselves.
  final _rows = <Object, FocusNode>{};

  /// An item that is in the next list too keeps its key, and with it the focus.
  List<(Object key, MenuItem item)> _keyed() {
    final seen = <Object, int>{};
    return [
      for (final item in widget.items)
        if (_nameOf(item) case final name)
          (
            (name, seen.update(name, (count) => count + 1, ifAbsent: () => 0)),
            item,
          ),
    ];
  }

  Object _nameOf(MenuItem item) => switch (item) {
    MenuHeader() || MenuSeparator() => item.runtimeType,
    MenuCaption(:final words) => (MenuCaption, words),
    MenuAction(:final label) => (MenuAction, label),
    MenuSplit(:final left, :final right) => (left.label, right.label),
    MenuChoice(:final label) => (MenuChoice, label),
  };

  FocusNode _rowOf(Object key) => _rows.putIfAbsent(
    key,
    () => FocusNode(canRequestFocus: false, skipTraversal: true),
  );

  @override
  void dispose() {
    _noItem.dispose();
    for (final row in _rows.values) {
      row.dispose();
    }
    super.dispose();
  }

  /// What can be pressed in each row that has something, from left to right.
  List<List<FocusNode>> get _stops => [
    for (final (key, _) in _keyed())
      if (_rowOf(key).traversalDescendants.toList() case final stops
          when stops.isNotEmpty)
        stops,
  ];

  void _goBy(int step) {
    final stops = _stops;
    if (stops.isEmpty) return;
    final at = stops.indexWhere((row) => row.any((it) => it.hasPrimaryFocus));
    final from = at < 0 && step < 0 ? 0 : at;
    _focus(stops[(from + step) % stops.length].first);
  }

  void _goAside(FocusNode Function(List<FocusNode> row) stopOf) {
    for (final row in _stops) {
      if (row.any((it) => it.hasPrimaryFocus)) return _focus(stopOf(row));
    }
  }

  void _focus(FocusNode stop) {
    // When the item goes or is turned off, the focus goes back to what had it
    // last.
    _noItem.requestFocus();
    stop.requestFocus();
    for (final policy in const [
      ScrollPositionAlignmentPolicy.keepVisibleAtStart,
      ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
    ]) {
      unawaited(
        Scrollable.ensureVisible(stop.context!, alignmentPolicy: policy),
      );
    }
  }

  void _press(VoidCallback? onTap) {
    if (ModalRoute.of(context) case final route?) {
      if (!route.isCurrent) return;
      route.navigator!.pop();
    }
    onTap?.call();
  }

  @override
  Widget build(BuildContext context) => OsmlTextScaleCap(
    child: CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.arrowDown): () => _goBy(1),
        const SingleActivator(LogicalKeyboardKey.arrowUp): () => _goBy(-1),
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
            _goAside((row) => row.first),
        const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
            _goAside((row) => row.last),
      },
      child: Focus.withExternalFocusNode(
        focusNode: _noItem,
        autofocus: true,
        includeSemantics: false,
        child: Padding(
          padding: EdgeInsets.only(bottom: widget.margins.bottom),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final (key, item) in _keyed())
                Focus.withExternalFocusNode(
                  key: ValueKey(key),
                  focusNode: _rowOf(key),
                  includeSemantics: false,
                  child: _drawingOf(item),
                ),
            ],
          ),
        ),
      ),
    ),
  );

  Widget _drawingOf(MenuItem item) {
    final margins = widget.margins;
    return switch (item) {
      MenuHeader() => _Header(item, margins),
      MenuCaption(:final words) => ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 28),
        child: Padding(
          padding: EdgeInsets.only(left: margins.words, top: 2, bottom: 6),
          child: Semantics(
            container: true,
            header: true,
            child: SpacedCapitals(words, ink: .secondInk),
          ),
        ),
      ),
      MenuAction(:final label) => Padding(
        padding: margins.frames - const EdgeInsets.symmetric(horizontal: 3),
        child: _ActionTarget(
          item,
          seed: 70 + label.length,
          pastFrame: const EdgeInsets.symmetric(horizontal: 2, vertical: 1),
          onPress: _press,
        ),
      ),
      MenuSplit(:final left, :final right) => Padding(
        padding: margins.frames - const EdgeInsets.symmetric(horizontal: 3),
        child: IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final (index, half) in [left, right].indexed)
                Expanded(
                  child: _ActionTarget(half, seed: 61 + index, onPress: _press),
                ),
            ],
          ),
        ),
      ),
      MenuChoice() => Padding(
        padding: EdgeInsets.symmetric(horizontal: margins.choices - 4),
        child: _ChoiceTarget(item, onPress: _press),
      ),
      MenuSeparator() => Padding(
        padding: margins.rules,
        child: const Rule(color: .borderStrong, seed: 60),
      ),
    };
  }
}

class _Header extends StatelessWidget {
  const _Header(this.header, this.margins);

  final MenuHeader header;
  final _Margins margins;

  @override
  Widget build(BuildContext context) {
    final MenuHeader(:cover, :title, :subtitle) = header;
    final double leastHeight;
    if (cover != null) {
      leastHeight = 50;
    } else {
      leastHeight = subtitle == null ? 26 : 42;
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          container: true,
          header: true,
          label: [title, ?subtitle].join('\n'),
          excludeSemantics: true,
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: leastHeight),
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: margins.words),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 14,
                children: [
                  if (cover != null)
                    SizedBox.square(dimension: 44, child: cover),
                  Expanded(child: _lines(context.osml)),
                ],
              ),
            ),
          ),
        ),
        Padding(
          padding: margins.rules,
          child: const Rule(color: .borderStrong, seed: 59),
        ),
      ],
    );
  }

  Widget _lines(OsmlTokens osml) {
    Widget line(
      String words,
      OsmlType step,
      OsmlColor ink,
      FontWeight weight,
    ) => Text(
      words,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: osml
          .type(step)
          .copyWith(color: osml.color(ink), fontWeight: weight),
    );

    final subtitle = header.subtitle;
    return Padding(
      // A line alone stands in the middle beside a cover.
      padding: EdgeInsets.only(
        top: header.cover != null && subtitle == null ? 13 : 2,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 1.5,
        children: [
          line(header.title, .body, .text, const FontWeight(650)),
          if (subtitle != null)
            line(subtitle, .detail, .textMuted, FontWeight.w400),
        ],
      ),
    );
  }
}

/// Takes what an item calls, or null for nothing.
typedef _OnPress = void Function(VoidCallback? onTap);

/// The least height of a row: that of a [MenuLine] and 3 pixels above and below
/// it.
const _rowHeight = 44.0;

bool _isHot(Set<WidgetState> states) =>
    states.contains(WidgetState.hovered) ||
    states.contains(WidgetState.focused);

const _hotWeight = FontWeight(650);

/// The press target of [action], which reaches 3 pixels past its frame.
class _ActionTarget extends StatelessWidget {
  const _ActionTarget(
    this.action, {
    required this.seed,
    this.pastFrame = EdgeInsets.zero,
    required this.onPress,
  });

  final MenuAction action;
  final int seed;

  /// How far the ground of one that a mouse is over reaches past the frame.
  final EdgeInsets pastFrame;
  final _OnPress onPress;

  ({OsmlColor frame, OsmlColor sign, OsmlColor label}) get _inks {
    if (!action._isOn) {
      return (frame: .border, sign: .textDisabled, label: .textDisabled);
    }
    return action.isDestructive
        ? (frame: .error, sign: .error, label: .error)
        : (frame: .borderStrong, sign: .firstInk, label: .text);
  }

  @override
  Widget build(BuildContext context) => Pressable(
    enabled: action._isOn,
    minHeight: _rowHeight,
    onTap: () => onPress(action.onTap),
    builder: (context, states) => Semantics(
      button: true,
      label: [action.label, ?action.disabledBecause].join('\n'),
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsets.all(3) - pastFrame,
        child: HotGround(
          isHot: _isHot(states),
          child: Padding(
            padding: pastFrame,
            child: Box(
              color: _inks.frame,
              seed: seed,
              child: PressedGround(
                isPressed: states.contains(WidgetState.pressed),
                child: _content(context.osml, isHot: _isHot(states)),
              ),
            ),
          ),
        ),
      ),
    ),
  );

  Widget _content(OsmlTokens osml, {required bool isHot}) => MenuLine(
    mark: Padding(
      padding: const EdgeInsets.only(left: 12),
      child: Align(
        alignment: Alignment.centerLeft,
        child: Sign(
          action.sign,
          label: action.label,
          size: .small,
          ink: _inks.sign,
        ),
      ),
    ),
    words: Text(
      action.label,
      style: osml
          .type(.body)
          .copyWith(
            color: osml.color(_inks.label),
            fontWeight: isHot ? _hotWeight : const FontWeight(480),
          ),
    ),
    reason: action.disabledBecause,
  );
}

/// The press target of [choice], which reaches past its slab.
class _ChoiceTarget extends StatelessWidget {
  const _ChoiceTarget(this.choice, {required this.onPress});

  final MenuChoice choice;
  final _OnPress onPress;

  @override
  Widget build(BuildContext context) => Pressable(
    minHeight: _rowHeight,
    onTap: () => onPress(choice.isChosen ? null : choice.onTap),
    builder: (context, states) => Semantics(
      button: true,
      checked: choice.isChosen,
      label: choice.label,
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
        child: _onGround(
          context.osml,
          isHot: _isHot(states),
          isPressed: states.contains(WidgetState.pressed),
        ),
      ),
    ),
  );

  Widget _onGround(
    OsmlTokens osml, {
    required bool isHot,
    required bool isPressed,
  }) {
    final style = osml.type(.body);
    if (choice.isChosen) {
      return Slab(
        nearSecondPrint: true,
        seed: 67,
        child: PressedGround(
          isPressed: isPressed,
          child: MenuLine(
            mark: Padding(
              padding: const EdgeInsets.only(right: 2),
              child: Center(
                child: SlabLabel(
                  OsmlSign.boxTick,
                  style: style.copyWith(
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ),
            words: SlabLabel(
              choice.label,
              style: style.copyWith(fontWeight: FontWeight.w700),
            ),
          ),
        ),
      );
    }
    return HotGround(
      isHot: isHot,
      child: PressedGround(
        isPressed: isPressed,
        child: MenuLine(
          words: Text(
            choice.label,
            style: style.copyWith(
              color: osml.color(.text),
              fontWeight: isHot ? _hotWeight : const FontWeight(420),
            ),
          ),
        ),
      ),
    );
  }
}
