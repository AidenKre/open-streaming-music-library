import 'package:flutter/widgets.dart';

import 'display.dart';
import 'rule.dart';
import 'tokens.dart';

enum SectionHeading {
  /// Small spaced capitals in the first ink.
  plain,

  /// A [Display] in [OsmlType.headingCompact], on a wide layout in
  /// [OsmlType.heading].
  display,
}

/// What 'See all >' does, and what a screen reader says in its place:
/// 'See all recently played'.
typedef SeeAll = ({String spokenLabel, VoidCallback onTap});

/// The head of a section of a page: its [title], 'See all >' at the right edge
/// when there is a [seeAll], and a [Rule] below.
///
/// It is as wide as the room it is given. The heading stands in the same place
/// with and without [seeAll]; at a text scale of 100% its middle is 24 pixels
/// below the top, and the rule is 16 pixels below that. A title that is too
/// long wraps beside 'See all >', and the section grows with it.
///
/// A screen reader reads [title] as it is written, as a heading.
class Section extends StatelessWidget {
  const Section(
    this.title, {
    super.key,
    this.heading = SectionHeading.plain,
    this.seeAll,
    this.ruled = true,
  });

  final String title;
  final SectionHeading heading;
  final SeeAll? seeAll;

  /// Whether the [Rule] is there.
  final bool ruled;

  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}
