import 'package:flutter/widgets.dart';

import 'tokens.dart';

/// One row of a [ChoiceList].
class Choice<T extends Object> {
  const Choice(
    this.value, {
    required this.title,
    required this.detail,
    this.mark,
    this.disabledBecause,
  }) : assert(title != '', 'A choice needs a title.'),
       assert(disabledBecause != '', 'A disabled choice says why.');

  /// What [ChoiceList.onChosen] reports for it. No two choices of a list have
  /// the same.
  final T value;

  /// '320 kbps'.
  final String title;

  /// The line under the title: 'AAC · 144 MB an hour'.
  final String detail;

  /// A word at the right end of the title's line, drawn in capitals: 'In use'.
  /// Any choice can have it, chosen or not.
  final String? mark;

  /// Why it cannot be chosen, a sentence below [detail]; null while it can.
  final String? disabledBecause;
}

/// Framed rows below each other, of which one can be chosen: it is a printed
/// slab with a tick at the left.
///
/// It shows what [chosen] says, and a press only reports.
///
/// It is as wide as the room it is given. A row is 48 pixels high and 6 from
/// the next one. It grows with its words, which break their lines before they
/// reach the mark or the edge. The words begin 54 pixels from the left in every
/// row, ticked or not.
///
/// A disabled choice has a frame in [OsmlColor.border] and its words in
/// [OsmlColor.textMuted], with the reason in [OsmlColor.warning]. It takes no
/// press and no focus. If it is the chosen one, it has the tick but no slab.
///
/// With the focus on a choice, the up and down arrow keys move it to the next
/// one that is not disabled and choose nothing; at both ends it stays.
///
/// A screen reader finds a group of radio buttons, each named by its title,
/// detail, mark and reason, a line for each, and with its place as the value:
/// '2 of 5'.
class ChoiceList<T extends Object> extends StatelessWidget {
  const ChoiceList({
    super.key,
    required this.choices,
    required this.chosen,
    required this.onChosen,
  });

  final List<Choice<T>> choices;

  /// The value of the chosen one, null while none is.
  final T? chosen;

  /// Called with the value of another choice than the [chosen] one.
  final ValueChanged<T> onChosen;

  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}
