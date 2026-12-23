import 'package:flutter/widgets.dart';

import 'tokens.dart';

/// Narrows a list to one kind of thing: a tick box and its name,
/// '[ ] Downloaded', pressed as a whole.
///
/// It shows what [isChosen] says, and a press only reports. It is 44 pixels
/// high and as wide as its text with 6 pixels at each side; in more room it
/// begins at the left. It is drawn pressed as a `Button` is. A disabled one is
/// in [OsmlColor.borderStrong] and still shows its tick.
///
/// A screen reader finds a checkbox named [label] and [count], ticked or not.
class Chip extends StatelessWidget {
  const Chip({
    super.key,
    required this.label,
    required this.isChosen,
    this.count,
    this.enabled = true,
    required this.onTap,
  }) : assert(label != '', 'A chip needs a label.');

  final String label;
  final bool isChosen;

  /// How many things there are of this kind, after the label: 'Waiting 1'.
  /// Null when it is not known, and then left out.
  final int? count;

  /// Whether it can be pressed. One that cannot takes no press and no focus.
  final bool enabled;

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}
