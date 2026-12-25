import 'package:flutter/widgets.dart';

import 'row_lines.dart';
import 'row_words.dart';
import 'track_row.dart';
import 'track_row_parts.dart';
import 'track_row_words.dart';

/// All that a compact [row] says from its title on where it has
/// [TrackRow.factsBeside]: the title with the facts at the right end of its
/// line, and the names under both.
class TrackRowWithFactsBeside extends StatelessWidget {
  const TrackRowWithFactsBeside(this.row, {super.key});

  final TrackRow row;

  @override
  Widget build(BuildContext context) =>
      LayoutBuilder(builder: (_, room) => _lines(room.maxWidth));

  Widget _lines(double width) => Column(
    mainAxisSize: .min,
    crossAxisAlignment: .stretch,
    spacing: 2.5,
    children: [
      Row(
        spacing: BesideLines.gap,
        children: [
          Expanded(child: TrackRowTitle(row, scrolls: row.isPlaying)),
          if (row.facts(strongInPlay: false) case final facts
              when facts.isNotEmpty)
            ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: BesideLines.largestShare * width,
              ),
              child: TrackRowPart(row, child: RowWords(facts, step: .detail)),
            ),
        ],
      ),
      if ([?row.artist, ?row.album] case final names when names.isNotEmpty)
        TrackRowPart(
          row,
          child: RowWords([
            for (final name in names) RowWord(name),
          ], step: .detail),
        ),
    ],
  );
}
