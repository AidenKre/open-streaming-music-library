import 'package:flutter/widgets.dart';

import 'panel_route.dart';

/// How wide a centred [Sheet] is where the window is wider than a phone, from
/// the narrowest. In a window with less room it is as wide as that allows.
enum SheetWidth {
  narrow(440),

  /// For a question with a few lines to read.
  medium(550),

  /// For rows with buttons.
  wide(740);

  const SheetWidth(this._pixels);

  final double _pixels;
}

/// A torn sheet of paper with tape at its upper corners, in a [PanelRoute],
/// which says by its [PanelRoute.place] where the sheet stands:
///
/// - centred, on a phone with 10 pixels of page at each side, otherwise as wide
///   as [width];
/// - from the bottom, with 6 pixels of page at each side. It is torn along the
///   top only, has one strip of tape, and a grip in the middle of its top.
///
/// It is as high as its content, and at most 85% of the room it is given. Then
/// what is above [buttons] scrolls.
class Sheet extends StatelessWidget {
  const Sheet({
    super.key,
    required this.name,
    this.showsName = true,
    this.width = SheetWidth.narrow,
    required this.child,
    this.buttons = const [],
  });

  /// What a screen reader says when the sheet opens.
  final String name;

  /// Whether [name] is also printed at the head of a centred sheet, where it
  /// scrolls with [child]. A sheet from the bottom never prints it.
  final bool showsName;

  /// Has no effect on a phone or on a sheet from the bottom.
  final SheetWidth width;

  /// The content, as high as it likes. In a centred sheet it stands inside the
  /// margins of the paper; from the bottom it has the whole width of it and
  /// begins below the grip, 30 pixels from the top edge.
  final Widget child;

  /// They stay in view at the foot of the sheet, the main one last. Those that
  /// fit stand side by side: on a phone they share the width, otherwise they
  /// stand at the right. If they do not fit, each has a line of its own, the
  /// main one on top.
  final List<Widget> buttons;

  @override
  Widget build(BuildContext context) =>
      throw UnimplementedError('A sheet ${width._pixels} pixels wide');
}
