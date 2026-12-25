import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/player/player_viewmodel.dart';
import 'package:frontend/features/queue/queue_viewmodel.dart';
import 'package:frontend/features/queue/view/queue_heads.dart';
import 'package:frontend/features/queue/view/queue_measures.dart';
import 'package:frontend/models/duration_text.dart';
import 'package:frontend/ui/common/cover.dart';
import 'package:frontend/ui/common/playing_bars.dart';
import 'package:frontend/ui/common/row_parts.dart';
import 'package:frontend/ui/common/row_press.dart';
import 'package:frontend/ui/design/marquee.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/rule.dart';
import 'package:frontend/ui/design/spaced_capitals.dart';

/// The current track among the rows of the queue, under 'Now playing' and
/// between two rules: its cover, title and artist, moving bars, and how far it
/// has played. It has no x and takes no tap, but the menu of a row.
class QueueCurrentTrack extends StatelessWidget {
  const QueueCurrentTrack(
    this.row,
    this.commands, {
    super.key,
    required this.measures,
  });

  final QueueRow row;
  final QueueCommands commands;
  final QueueMeasures measures;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(left: measures.left, right: measures.right),
      child: Column(
        crossAxisAlignment: .start,
        children: [
          const Rule(color: .borderStrong, seed: 44),
          SizedBox(height: measures.belowRule),
          const SpokenHeading(
            child: SpacedCapitals('Now playing', ink: .secondInk),
          ),
          Expanded(
            child: RowPress(
              id: '${row.entryId}',
              spokenText: [row.title, ?row.artist, 'Playing'].join(', '),
              tickBox: null,
              takesTap: false,
              actions: const [],
              onTap: (_) {},
              onLongPress: (_, anchor) =>
                  commands.longPressRow(row.entryId, anchor),
              onRightClick: (_, anchor) =>
                  commands.rightClickRow(row.entryId, anchor),
              onMore: null,
              builder: (_) => _line(context),
            ),
          ),
          const Rule(color: .borderStrong, seed: 45),
        ],
      ),
    );
  }

  Widget _line(BuildContext context) => Row(
    children: [
      SizedBox.square(
        dimension: CoverRowMeasures.coverSize,
        child: Cover(row.coverArtId, seed: row.entryId),
      ),
      const SizedBox(width: CoverRowMeasures.coverGap),
      Expanded(child: ExcludeSemantics(child: _texts(context))),
      SizedBox(width: context.osml.space(.sm)),
      _Position(row.length),
    ],
  );

  Widget _texts(BuildContext context) {
    final osml = context.osml;
    return Column(
      mainAxisSize: .min,
      crossAxisAlignment: .start,
      children: [
        Row(
          spacing: osml.space(.sm),
          children: [
            Flexible(
              child: Marquee(
                lines: [
                  MarqueeLine(
                    row.title,
                    style: osml
                        .type(.body)
                        .copyWith(
                          color: osml.color(.text),
                          fontWeight: FontWeight.w600,
                        ),
                  ),
                ],
              ),
            ),
            const PlayingBars(),
          ],
        ),
        if (row.artist case final artist?)
          Text(
            artist,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: osml.type(.detail).copyWith(color: osml.color(.textMuted)),
          ),
      ],
    );
  }
}

/// '1:48 / 4:12', or the position alone where the [length] is not known.
class _Position extends ConsumerWidget {
  const _Position(this.length);

  final Duration? length;

  static String _typed(Duration time) =>
      formatTrackDuration(time.inMilliseconds / Duration.millisecondsPerSecond);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final osml = context.osml;
    final position = ref.watch(playerPositionProvider);
    return Text(
      [position, ?length].map(_typed).join(' / '),
      style: osml.type(.body).copyWith(color: osml.color(.textMuted)),
    );
  }
}
