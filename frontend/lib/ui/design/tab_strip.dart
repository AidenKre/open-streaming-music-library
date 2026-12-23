import 'package:flutter/widgets.dart';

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

class _TabStripState<T extends Object> extends State<TabStrip<T>> {
  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}
