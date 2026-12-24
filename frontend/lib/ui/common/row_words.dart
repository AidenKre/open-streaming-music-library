import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/tokens.dart';
import 'package:frontend/ui/design/tooltip.dart';
import 'package:frontend/ui/design/typed_width.dart';

/// What a screen reader says of a row in which nothing can play.
const spokenCannotPlay = 'Can’t play now';

/// One thing a row says, in a line with others.
@immutable
class RowWord {
  /// A fact of the item: its artist, its length.
  const RowWord(this.text, {this.ink, this.weight})
    : isState = false,
      isInCapitals = false;

  /// How the item stands: 'Saved', 'Damaged'. It is set closer to the word
  /// before it than a fact.
  const RowWord.state(this.text, {this.ink, this.isInCapitals = false})
    : isState = true,
      weight = null;

  /// Stands beside the moving bars.
  static const playing = RowWord(
    'Playing',
    ink: .firstInk,
    weight: FontWeight(650),
  );

  final String text;

  /// Null for the ink of the line.
  final OsmlColor? ink;

  /// Null for the weight of the line.
  final FontWeight? weight;
  final bool isState;

  /// Whether it is typed in small, wide capitals.
  final bool isInCapitals;

  TextStyle? _styleIn(OsmlTokens osml) {
    final color = ink == null ? null : osml.color(ink!);
    if (!isInCapitals) return TextStyle(color: color, fontWeight: weight);
    return osml
        .type(.detail)
        .copyWith(
          color: color,
          letterSpacing: 1.4,
          fontWeight: FontWeight.w600,
        );
  }
}

/// Words of a row on one line with dots between them, cut with '…' where there
/// is no room for all.
class RowWords extends StatelessWidget {
  const RowWords(
    this.words, {
    super.key,
    this.step = .body,
    this.ink = .textMuted,
    this.startsWithDot = false,
    this.explanation,
  });

  final List<RowWord> words;
  final OsmlType step;
  final OsmlColor ink;

  /// Whether they begin with a dot, for other words stand before them.
  final bool startsWithDot;

  /// Shown beside the words while a mouse is over them; null for none. The row
  /// speaks it.
  final String? explanation;

  /// Between two facts of a row.
  static const betweenFacts = '  ·  ';

  /// How [words] are typed.
  static TextSpan spanOf(
    OsmlTokens osml,
    List<RowWord> words, {
    OsmlType step = .body,
    OsmlColor ink = .textMuted,
    bool startsWithDot = false,
  }) => TextSpan(
    style: osml.type(step).copyWith(color: osml.color(ink)),
    children: [
      for (final (index, word) in words.indexed) ...[
        if (index > 0 || startsWithDot)
          TextSpan(text: word.isState ? ' · ' : betweenFacts),
        TextSpan(
          text: word.isInCapitals ? word.text.toUpperCase() : word.text,
          style: word._styleIn(osml),
        ),
      ],
    ],
  );

  @override
  Widget build(BuildContext context) {
    final line = Text.rich(
      spanOf(
        context.osml,
        words,
        step: step,
        ink: ink,
        startsWithDot: startsWithDot,
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    final explanation = this.explanation;
    if (explanation == null) return line;
    return Tooltip(message: explanation, child: line);
  }
}

/// [facts] and after them [state] on one line. The [state] is only cut where it
/// does not fit alone: the [facts] give way to it, and are left out where
/// nothing of use would remain of them.
class FactsAndState extends StatelessWidget {
  const FactsAndState({
    super.key,
    required this.facts,
    required this.state,
    this.step = .body,
    this.ink = .textMuted,
  });

  final List<RowWord> facts;

  /// Null for none.
  final RowWord? state;
  final OsmlType step;
  final OsmlColor ink;

  static const _leastFacts = 24.0;

  @override
  Widget build(BuildContext context) {
    final state = this.state;
    if (state == null) return RowWords(facts, step: step, ink: ink);

    final alone = RowWords([state], step: step, ink: ink);
    if (facts.isEmpty) return alone;
    return LayoutBuilder(
      builder: (context, room) {
        final after = RowWords.spanOf(
          context.osml,
          [state],
          step: step,
          ink: ink,
          startsWithDot: true,
        );
        final left = room.maxWidth - typedWidth(context, after);
        if (left < _leastFacts) return alone;
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: RowWords(facts, step: step, ink: ink),
            ),
            RowWords([state], step: step, ink: ink, startsWithDot: true),
          ],
        );
      },
    );
  }
}

/// How a card or a row with a line of its own for each fact types [lines]: each
/// on one line, the last one with [state] after it. Without [lines] the [state]
/// has a line to itself.
List<Widget> factLinesWithState(
  List<String> lines,
  RowWord? state, {
  OsmlColor ink = .textMuted,
}) => [
  for (final (index, line) in lines.indexed)
    FactsAndState(
      facts: [RowWord(line)],
      state: index == lines.length - 1 ? state : null,
      step: .detail,
      ink: ink,
    ),
  if (lines.isEmpty && state != null)
    FactsAndState(facts: const [], state: state, step: .detail, ink: ink),
];
