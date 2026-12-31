import 'package:flutter/widgets.dart';
import 'package:frontend/features/queue/queue_viewmodel.dart';
import 'package:frontend/features/queue/view/queue_measures.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/models/duration_text.dart';
import 'package:frontend/models/facts_text.dart';
import 'package:frontend/ui/common/row_words.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/spaced_capitals.dart';
import 'package:frontend/ui/design/spoken_heading.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';
import 'package:frontend/ui/design/tokens.dart';

/// '7 tracks  ·  28 min' as the queue draws what is still to come. Null while
/// nothing is, or while that is not known.
String? toComeLine(QueueState state) =>
    joinKnownFacts(_toComeFacts(state), separator: RowWords.betweenFacts);

List<String> _toComeFacts(QueueState state) {
  final QueueState(:queuedCount, :queuedLength) = state;
  if (queuedCount == null || queuedCount == 0) return const [];
  return [
    countText(queuedCount, '1 track', 'tracks'),
    if (queuedLength != null)
      formatListeningTime(
        queuedLength.inMilliseconds / Duration.millisecondsPerSecond,
      ),
  ];
}

/// The [toComeLine] as the queue has it beside or below its name, spoken with
/// narrower gaps.
class QueueToCome extends StatelessWidget {
  const QueueToCome(this.state, {super.key});

  final QueueState state;

  @override
  Widget build(BuildContext context) => Text(
    toComeLine(state) ?? '',
    semanticsLabel: joinKnownFacts(_toComeFacts(state)) ?? '',
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
    style: context.osml
        .type(.detail)
        .copyWith(color: context.osml.color(.textMuted)),
  );
}

/// QUEUE with what is to come after it in the same line: the head of the queue
/// in the player.
class QueueHead extends StatelessWidget {
  const QueueHead(this.state, {super.key, required this.measures});

  final QueueState state;
  final QueueMeasures measures;

  @override
  Widget build(BuildContext context) => OsmlLayoutBuilder(
    builder: (context, layout) =>
        _inLine(context, isWide: layout.atLeast(.wide)),
  );

  Widget _inLine(BuildContext context, {required bool isWide}) => SizedBox(
    // The words reach a little into the empty room of the heading below.
    height: (isWide ? 22 : 13) * textScaleOf(context),
    child: Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned(
          left: measures.left + (isWide ? 2 : -6),
          right: measures.right,
          top: 0,
          child: Row(
            spacing: isWide ? 50 : 18,
            children: [
              const SpokenHeading(
                child: SpacedCapitals('Queue', ink: .firstInk),
              ),
              Expanded(child: QueueToCome(state)),
            ],
          ),
        ),
      ],
    ),
  );
}

/// [text] above a group of rows, with Clear at the right end where [onClear] is
/// given. A long one goes on in a second line, and is cut there.
class QueueGroupHeading extends StatelessWidget {
  const QueueGroupHeading(
    this.text, {
    super.key,
    required this.ink,
    required this.measures,
    required this.onClear,
  });

  final String text;
  final OsmlColor ink;
  final QueueMeasures measures;
  final VoidCallback? onClear;

  @override
  Widget build(BuildContext context) {
    final onClear = this.onClear;
    return Padding(
      padding: EdgeInsets.only(left: measures.left, right: measures.right),
      child: Row(
        spacing: context.osml.space(.sm),
        children: [
          Expanded(
            child: Align(
              // Without a button beside it, it stands nearer to its rows.
              alignment: onClear == null ? _nearRows : .centerLeft,
              child: SpokenHeading(
                child: DefaultTextStyle.merge(
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  child: SpacedCapitals(text, ink: ink, isTight: true),
                ),
              ),
            ),
          ),
          if (onClear != null)
            SizedBox(
              height: 44,
              child: Button(
                label: 'Clear',
                sign: .close,
                size: .small,
                onTap: onClear,
              ),
            ),
        ],
      ),
    );
  }

  static const _nearRows = Alignment(-1, 0.5);
}
