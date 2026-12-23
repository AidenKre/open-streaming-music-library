import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/tokens.dart';
import 'package:frontend/ui/design/tooltip.dart';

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
    this.explanation,
  });

  final List<RowWord> words;
  final OsmlType step;
  final OsmlColor ink;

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
  }) => TextSpan(
    style: osml.type(step).copyWith(color: osml.color(ink)),
    children: [
      for (final (index, word) in words.indexed) ...[
        if (index > 0) TextSpan(text: word.isState ? ' · ' : betweenFacts),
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
      spanOf(context.osml, words, step: step, ink: ink),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    final explanation = this.explanation;
    if (explanation == null) return line;
    return Tooltip(message: explanation, child: line);
  }
}

/// How wide [span] is typed in one line at [context].
double typedWidth(BuildContext context, TextSpan span) {
  final painter = TextPainter(
    text: span,
    textDirection: Directionality.of(context),
    textScaler: MediaQuery.textScalerOf(context),
    maxLines: 1,
  )..layout();
  final width = painter.width;
  painter.dispose();
  return width;
}
