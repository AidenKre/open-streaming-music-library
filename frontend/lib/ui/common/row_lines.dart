import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/typed_width.dart';

import 'playing_bars.dart';
import 'row_action.dart';
import 'row_buttons.dart';
import 'row_words.dart';

/// The lines of a row, with its actions at their right. The actions take room
/// from the lines only while they are shown.
class LinesBesideActions extends StatelessWidget {
  const LinesBesideActions({
    super.key,
    required this.lines,
    required this.actions,
    required this.areActionsShown,
    this.leastLinesWidth = 0,
  });

  /// Gives the lines, and what stands beside them, for the width that is left.
  final Widget Function(BuildContext context, double width) lines;

  /// Empty for none.
  final List<RowAction> actions;
  final bool areActionsShown;

  /// The room that the actions leave to the lines.
  final double leastLinesWidth;

  /// The largest part of the room that the actions of a row take.
  static const actionsShare = 0.65;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, room) => Row(
      children: [
        Expanded(
          child: LayoutBuilder(
            builder: (context, open) => lines(context, open.maxWidth),
          ),
        ),
        if (actions.isNotEmpty)
          ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: math.min(
                actionsShare * room.maxWidth,
                math.max(0, room.maxWidth - leastLinesWidth),
              ),
            ),
            child: RowActionButtons(
              actions,
              isShown: areActionsShown,
              isSmall: false,
            ),
          ),
      ],
    ),
  );
}

/// What stands beside the lines of a row: the moving bars where it [hasBars],
/// and the [words] after them.
class BesideLines extends StatelessWidget {
  const BesideLines(
    this.words, {
    super.key,
    required this.hasBars,
    this.hasGap = true,
    this.explanation,
  });

  final List<RowWord> words;
  final bool hasBars;

  /// Whether the lines are kept [gap] pixels away.
  final bool hasGap;

  /// See [RowWords.explanation].
  final String? explanation;

  /// Before what stands beside the lines.
  static const gap = 12.0;

  /// The largest part of the room that all beside the lines takes.
  static const largestShare = 0.6;

  double get _afterBars => words.isEmpty ? 3 : 11;

  /// How wide it is at [context] with all its words.
  double widthAt(BuildContext context) =>
      (hasGap ? gap : 0) +
      (hasBars ? PlayingBars.widthAt(context) + _afterBars : 0) +
      typedWidth(context, RowWords.spanOf(context.osml, words)).ceilToDouble();

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      if (hasGap) const SizedBox(width: gap),
      if (hasBars) ...[const PlayingBars(), SizedBox(width: _afterBars)],
      if (words.isNotEmpty)
        Flexible(child: RowWords(words, explanation: explanation)),
    ],
  );
}
