import 'package:flutter/widgets.dart';

import 'notice_banner.dart';
import 'sign.dart';
import 'tokens.dart';

/// The row below a [NoticeBanner] that stands for the notices it hides:
/// '+ 2 more notifications >', with an x of its own at the right end.
///
/// All of it but the x is one press target. Where the words do not fit in one
/// line it says '2 more'. It is as wide as its parent makes it and 44 pixels
/// high, in a target of 48. The frame has wide gaps; the [OsmlSign.add] is in
/// [OsmlColor.secondInk] and the [OsmlSign.forward] in [OsmlColor.firstInk].
///
/// A screen reader hears '2 more notifications' as a button, also where the
/// words are short, and the x as 'Dismiss 2 more notifications'.
class MoreNoticesRow extends StatelessWidget {
  const MoreNoticesRow({
    super.key,
    required this.count,
    required this.onTap,
    required this.onDismiss,
  }) : assert(count > 0, 'The row stands for at least one notice.');

  /// How many notices it stands for.
  final int count;

  /// Called for a press on the row.
  final VoidCallback onTap;

  /// Called for a press on the x.
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}
