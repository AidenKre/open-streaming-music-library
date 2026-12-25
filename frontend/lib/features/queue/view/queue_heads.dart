import 'package:flutter/widgets.dart';
import 'package:frontend/features/queue/queue_viewmodel.dart';
import 'package:frontend/features/queue/view/queue_measures.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/models/duration_text.dart';
import 'package:frontend/models/facts_text.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/display.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/spaced_capitals.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';
import 'package:frontend/ui/design/tokens.dart';

/// '7 tracks · 28 min': what is still to come. Null while nothing is, or while
/// that is not known.
String? toComeLine(QueueState state) {
  final QueueState(:queuedCount, :queuedLength) = state;
  if (queuedCount == null || queuedCount == 0) return null;
  return joinKnownFacts([
    countText(queuedCount, '1 track', 'tracks'),
    if (queuedLength != null)
      formatInMinutes(
        queuedLength.inMilliseconds / Duration.millisecondsPerSecond,
      ),
  ]);
}

/// QUEUE with the [toComeLine]: over it in the docked panel, before it in the
/// player.
class QueueHead extends StatelessWidget {
  const QueueHead(
    this.state,
    this.placement, {
    super.key,
    required this.measures,
  });

  final QueueState state;
  final QueuePlacement placement;
  final QueueMeasures measures;

  @override
  Widget build(BuildContext context) => placement == .docked
      ? _titled(context)
      : OsmlLayoutBuilder(
          builder: (context, layout) =>
              _inLine(context, isWide: layout.atLeast(.wide)),
        );

  Widget _toCome(BuildContext context) => Text(
    (toComeLine(state) ?? '').replaceAll(' · ', '  ·  '),
    semanticsLabel: toComeLine(state) ?? '',
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
    style: context.osml
        .type(.detail)
        .copyWith(color: context.osml.color(.textMuted)),
  );

  Widget _titled(BuildContext context) => SizedBox(
    height: 93 * textScaleOf(context),
    child: Stack(
      children: [
        Positioned(
          left: measures.left,
          top: 22,
          child: const Display('Queue', step: .displayCompact),
        ),
        Positioned(
          left: measures.left,
          right: measures.right,
          bottom: 5,
          child: _toCome(context),
        ),
      ],
    ),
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
              Expanded(child: _toCome(context)),
            ],
          ),
        ),
      ],
    ),
  );
}

/// Has a screen reader find [child] among the headings of a page.
class SpokenHeading extends StatelessWidget {
  const SpokenHeading({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) =>
      Semantics(container: true, header: true, child: child);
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
