import 'package:flutter/widgets.dart';

import 'panel_area.dart';
import 'paper_grain.dart';
import 'sheet.dart';
import 'sign.dart';
import 'slab.dart';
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
  Widget build(BuildContext context) => throw UnimplementedError();
}

enum MenuWidth {
  /// For a few choices.
  narrow(240),
  regular(330);

  const MenuWidth(this._pixels);

  final double _pixels;
}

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
  Widget build(BuildContext context) =>
      throw UnimplementedError('A menu ${width._pixels} pixels wide.');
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
}) => throw UnimplementedError();
