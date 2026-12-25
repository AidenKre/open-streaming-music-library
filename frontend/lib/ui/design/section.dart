import 'package:flutter/widgets.dart';

import 'display.dart';
import 'layout.dart';
import 'osml_theme.dart';
import 'pressable.dart';
import 'rule.dart';
import 'spaced_capitals.dart';
import 'spoken_heading.dart';
import 'text_scale_cap.dart';
import 'tokens.dart';

// The measures here are from the approved drawing: see tokens.dart.

enum SectionHeading {
  /// Small spaced capitals in the first ink.
  plain,

  /// A [Display] in [OsmlType.headingCompact], on a wide layout in
  /// [OsmlType.heading].
  display,
}

/// What 'See all >' is printed in.
enum SeeAllInk {
  /// The quiet ink of a detail.
  muted(OsmlColor.textMuted, FontWeight.w400),

  /// The ink of a plain heading, slightly bolder than running text.
  firstInk(OsmlColor.firstInk, OsmlWeight.medium);

  const SeeAllInk(this._color, this._weight);

  final OsmlColor _color;
  final FontWeight _weight;
}

/// What 'See all >' does, and what a screen reader says in its place:
/// 'See all recently played'.
typedef SeeAll = ({String spokenLabel, VoidCallback onTap});

/// The head of a section of a page: its [title], 'See all >' at the right edge
/// when there is a [seeAll], or a [note] there, and a [Rule] below.
///
/// It is as wide as the room it is given. The heading stands in the same place
/// with and without them; at a text scale of 100% its middle is 24 pixels
/// below the top, and the rule is 16 pixels below that. A title that is too
/// long wraps beside them, and the section grows with it.
///
/// A screen reader reads [title] as it is written, as a heading.
class Section extends StatelessWidget {
  const Section(
    this.title, {
    super.key,
    this.heading = SectionHeading.plain,
    this.seeAll,
    this.seeAllInk = SeeAllInk.muted,
    this.note,
    this.ruled = true,
  }) : assert(
         note == null || seeAll == null,
         'Only one of the two stands at the right end.',
       );

  final String title;
  final SectionHeading heading;
  final SeeAll? seeAll;
  final SeeAllInk seeAllInk;

  /// A detail at the right end, such as the order of the rows: 'Largest first'.
  final String? note;

  /// Whether the [Rule] is there.
  final bool ruled;

  /// The least height, which holds the press target of the action also when
  /// there is none.
  static const _minHeight = 48.0;

  @override
  Widget build(BuildContext context) => OsmlTextScaleCap(
    child: Stack(
      children: [
        // Under the action, which takes presses as far down as the rule.
        if (ruled)
          Positioned(
            left: 0,
            right: 0,
            bottom: 2,
            child: Rule(color: .borderStrong, seed: title.length + 3),
          ),
        ConstrainedBox(
          constraints: const BoxConstraints(minHeight: _minHeight),
          child: Row(
            spacing: context.osml.space(.sm),
            children: [
              Expanded(
                child: Padding(
                  padding: EdgeInsets.symmetric(
                    vertical: context.osml.space(.sm),
                  ),
                  child: switch (heading) {
                    .plain => _PlainHeading(title),
                    .display => OsmlLayoutBuilder(
                      builder: (_, layout) => Display(
                        title,
                        step: layout.responsive(
                          compact: .headingCompact,
                          wide: .heading,
                        ),
                      ),
                    ),
                  },
                ),
              ),
              if (seeAll case final seeAll?)
                _SeeAllAction(seeAll, ink: seeAllInk),
              if (note case final note?)
                Text(
                  note,
                  style: context.osml
                      .type(.detail)
                      .copyWith(color: context.osml.color(.textMuted)),
                ),
            ],
          ),
        ),
      ],
    ),
  );
}

class _PlainHeading extends StatelessWidget {
  const _PlainHeading(this.title);

  final String title;

  @override
  Widget build(BuildContext context) => SpokenHeading(
    child: Padding(
      padding: EdgeInsets.only(left: context.osml.space(.xxs)),
      child: SpacedCapitals(title, ink: .firstInk),
    ),
  );
}

class _SeeAllAction extends StatelessWidget {
  const _SeeAllAction(this.seeAll, {required this.ink});

  final SeeAll seeAll;
  final SeeAllInk ink;

  @override
  Widget build(BuildContext context) => Pressable(
    onTap: seeAll.onTap,
    builder: (context, _) => Semantics(
      button: true,
      label: seeAll.spokenLabel,
      excludeSemantics: true,
      child: Text(
        'See all >',
        style: context.osml
            .type(.body)
            .copyWith(
              color: context.osml.color(ink._color),
              fontWeight: ink._weight,
            ),
      ),
    ),
  );
}
