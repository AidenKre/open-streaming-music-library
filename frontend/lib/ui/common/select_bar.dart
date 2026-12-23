import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/sign.dart';

import 'row_action.dart';

/// What the last button of a [SelectBar] does.
enum SelectBarExit {
  /// Leaves the select mode.
  cancel('Cancel', sign: .close),

  /// Empties the selection.
  clear('Clear');

  const SelectBarExit(this.label, {this.sign});

  final String label;
  final OsmlSign? sign;
}

/// The button beside the actions of a [SelectBar] that opens a menu.
typedef SelectBarMenu = ({String spokenLabel, VoidCallback onTap});

/// The bar of a page in select mode, for the bottom slot of the page: how much
/// is selected and what can be done with it. It draws the ground under itself
/// and is as wide as the room it is given.
///
/// On a compact layout the texts stand beside the button of the [exit], and
/// the [actions] and the [menu] under them, over the whole width. The actions
/// share their line equally; those that do not fit with their label in one line
/// go on in the next one, in the same order. The [destructive] action has the
/// last line for itself. With one line of actions the bar is 126 pixels high.
///
/// On a wide layout all of them stand in one line, 74 pixels high, with the
/// button of the [exit] at the right end and the [destructive] action before
/// it. Where that line is too short, they go on in more lines too.
///
/// While nothing is selected, only the button of the [exit] can be pressed. A
/// screen reader says what is selected each time it changes.
class SelectBar extends StatelessWidget {
  const SelectBar({
    super.key,
    required this.count,
    this.selectedText,
    this.secondLine,
    required this.actions,
    this.menu,
    this.destructive,
    required this.exit,
    required this.onExit,
  }) : assert(actions.length > 0, 'A select bar needs an action.');

  /// How many are selected.
  final int count;

  /// What is selected where a number alone does not say it: '3 albums + 4
  /// tracks'. Null for '3 selected'. It goes on in more lines and is never cut.
  final String? selectedText;

  /// More about the selection, in one line that is cut with '…'. Null for none.
  final String? secondLine;

  /// The first one is the main one.
  final List<RowAction> actions;

  /// Stands after the [actions], with [OsmlSign.down] in the place of a label.
  final SelectBarMenu? menu;

  /// What cannot be undone: 'Delete 41 downloads'.
  final RowAction? destructive;

  final SelectBarExit exit;
  final VoidCallback onExit;

  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}
