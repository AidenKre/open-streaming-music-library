import 'package:flutter/widgets.dart';

import 'button.dart';
import 'sign.dart';
import 'tokens.dart';

/// The button of a [Toast], such as 'Undo' with [OsmlSign.undo]. [onTap] runs
/// at most once.
typedef ToastButton = ({String label, OsmlSign? sign, VoidCallback onTap});

/// A short message over the page that goes by itself: a [title], a second line
/// and a button.
///
/// It stays 4 seconds, or 8 with an [action], and twice as long while the
/// system asks for accessible navigation, as it does with a screen reader on.
/// While a mouse is over it or the keyboard focus is in it, its time stands
/// still, and it goes on from there afterwards. Neither a rebuild nor reduced
/// motion changes the time.
///
/// The parent shows one toast at a time, each under a [key] of its own. One
/// with another key takes the place of the one shown: it has a time of its own,
/// and [onEnd] of the first is not called any more.
///
/// It is as wide as its parent makes it and 58 pixels high, with the lines in
/// the middle of the height, a [title] alone too. A text that is too long goes
/// on in more lines, and the toast grows. Narrower than 380 pixels it has a
/// slightly smaller [title]. It is a cut paper in [OsmlColor.panelAlt] in a
/// closed frame in [OsmlColor.firstInk], with a hatched print in that ink out
/// of register under it and a soft shadow. A press on it does not reach what is
/// behind.
///
/// A screen reader announces the [title] and the [detail] when it appears, also
/// when the toast before it said the same.
class Toast extends StatefulWidget {
  const Toast({
    required Key super.key,
    required this.title,
    this.detail,
    this.action,
    required this.onEnd,
  }) : assert(title != '', 'A toast needs a title.');

  final String title;

  /// The line under [title]; null when there is none.
  final String? detail;

  /// A small [Button] at the right end; null when there is none.
  final ToastButton? action;

  /// Called once, when the time is over or the button is pressed. The parent
  /// then takes the toast away. After a press it is called before the callback
  /// of the button, so a toast which that one shows stays.
  final VoidCallback onEnd;

  @override
  State<Toast> createState() => _ToastState();
}

class _ToastState extends State<Toast> {
  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}
